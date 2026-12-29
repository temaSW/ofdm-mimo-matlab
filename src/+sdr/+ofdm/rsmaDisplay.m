function lines=rsmaDisplay(ax,x,c)
%RSMADISPLAY Draw only measurements bound to the selected episode.
if ~isempty(x), c=x.Config; end
names=["Common","Private до SIC","Private после SIC","Спектр IQ, кГц","|H1|, |H2| по тонам"];
for u=1:2
    for k=1:5
        a=ax(u,k); cla(a); grid(a,'on'); title(a,"UE"+u+"   "+names(k));
    end
end
lines=strings(6,1);
nodes=sdr.ofdm.muFastNodes(c);
for device=nodes.Devices
    r=c.Fast.OwnerRadio(string({c.Fast.OwnerRadio.OwnerID})==device.OwnerID);
    if ~isempty(x) && isfield(x,'Native') && isfield(x.Native,char(device.OwnerID))
        stats=x.Native.(char(device.OwnerID));
        if isfield(stats,'HardwareUsed') && stats.HardwareUsed
            r.RxGainDb=stats.AppliedRxGainDb; r.TxGainDb=stats.AppliedTxGainDb;
        end
    end
    lines(1)=lines(1)+sprintf('%s %s RX%s TX%s dB %.2g/%.2g   ',device.OwnerID, ...
        device.RadioID,mat2str(r.RxGainDb),mat2str(r.TxGainDb),r.RMSAmplitude,r.PeakAmplitude);
end
lines(2)=sprintf('Профиль DL/UL %.1f/%.1f МГц   Fs %.2f МГц   M %s   окно %.2f с   BER недоступен', ...
    c.MU.DownlinkFrequencyHz/1e6,c.MU.UplinkFrequencyHz/1e6,c.SampleRateHz/1e6, ...
    mat2str(c.RSMA.ModulationOrders),c.Fast.MaxSeconds);
if ~isempty(x) && isfield(x,'Native') && isfield(x.Native,char(nodes.BSOwnerID))
    stats=x.Native.(char(nodes.BSOwnerID));
    if isfield(stats,'HardwareUsed') && stats.HardwareUsed
        lines(2)=sprintf('BS readback DL/UL %.4f/%.4f МГц   Fs %.4f МГц   M %s   BER недоступен', ...
            stats.AppliedTxFrequencyHz/1e6,stats.AppliedRxFrequencyHz/1e6, ...
            stats.AppliedRxSampleRateHz/1e6,mat2str(c.RSMA.ModulationOrders));
    end
end
lines(2)=lines(2)+"   DATA "+c.NumDataSymbols;
if isfield(c.RSMA,'Goodput')
    lines(2)=replace(lines(2),"M []","MCS auto")+"   NR LDPC";
    if ~isempty(x) && isfield(x.BS.Design,'MCS')
        lines(2)=lines(2)+"   C/P1/P2 "+mat2str(x.BS.Design.MCS)+ ...
            "   прогноз BLER UE, % "+mat2str(100*x.BS.Design.MessageBLER,3);
    end
elseif isfield(c.RSMA,'NRCodeRates') && ~isempty(c.RSMA.NRCodeRates)
    lines(2)=lines(2)+"   NR LDPC R "+mat2str(c.RSMA.NRCodeRates,12);
else
    lines(2)=lines(2)+"   без FEC";
end
if isempty(x), return; end
b=x.BS; d=b.Design; age=b.Age; n=[NaN NaN]; speed=NaN;
if isfield(b,'Duration') && b.Duration>0, speed=x.Totals.Bits/b.Duration/1000; end
for u=1:2
    if isempty(b.CSI{u}), continue; end
    n(u)=b.CSI{u}.Noise; plot(ax(u,5),c.ActiveCarriers,abs(b.CSI{u}.H)); grid(ax(u,5),'on');
    title(ax(u,5),"UE"+u+"   |H1|, |H2|");
end
se=NaN; power="—"; source="";
if ~isempty(d), se=d.Rates.SumSE; power=mat2str(d.PowerFractions,3); source=d.PowerSource; end
if isfield(b,'Bootstrap') && sdr.ofdm.muFastEmbeddedCSI(c)
    if b.Bootstrap
        source="TX1 без CSI ("+b.BootstrapReason+")";
    else
        source=source+" по DATA №"+b.CSISourceSequence;
    end
end
if isfield(d,'ModeGoodputKbps')
    rates=compose("%.1f",d.ModeGoodputKbps);
    rates(~isfinite(d.ModeGoodputKbps))="—";
    lines(7)=sprintf('Канал ρ %.3f   κ %.2f   потери ZF %.2f дБ   Прогноз, кбит/с   SDMA %s   C+P %s   только C %s   один P %s', ...
        d.ChannelCorrelation,d.ConditionNumber,d.ZFLossDB,rates(1),rates(2),rates(3),rates(4));
end
lines(3)=sprintf('BS  %s %s   CSI %.1f мс   N %s   CSI-СЭ %.2f бит/с/Гц   goodput %.2f кбит/с   C/P1/P2 %s', ...
    source,power,1e3*age,mat2str(n,3),se,speed,label(b.Delivery));
lines(4)=sprintf('BS CSI %s  status %s  ACK %s  NACK %s  неизвестно %s  timeout %d   потери CSI %s / status %s', ...
    mat2str(x.Totals.CSI),mat2str(x.Totals.Status),mat2str(x.Totals.ACK), ...
    mat2str(x.Totals.NACK),mat2str(x.Totals.Unknown),b.Timeout, ...
    mat2str(x.Totals.LostCSI),mat2str(x.Totals.LostStatus));
if isfield(x.Totals,'UserBits') && isfield(b,'Duration') && b.Duration>0
    lines(4)=lines(4)+sprintf('   Сообщения UE1/UE2 %.2f/%.2f кбит/с', ...
        x.Totals.UserBits/b.Duration/1000);
end
for u=1:2
    text="—"; if ~isempty(b.Status{u}), text=label(b.Status{u}.State); end
    lines(u+4)="UE"+u+" BS "+text+"   CRC —";
    y=x.UE{u}; if isempty(y), continue; end
    if ~isempty(y.IQ)
        iq=y.IQ; m=numel(iq); freq=(-floor(m/2):ceil(m/2)-1)*c.SampleRateHz/m/1000;
        plot(ax(u,4),freq,20*log10(abs(fftshift(fft(iq)))/m+eps));
        title(ax(u,4),"UE"+u+"   IQ, дБ / кГц");
    end
    z=y.Decoded; if isempty(z), continue; end
    report=sdr.ofdm.rsmaStatus(z,u);
    sinr=[NaN NaN]; snr=NaN;
    if isfield(d,'CSISINRdB')
        sinr=d.CSISINRdB(u,:);
    elseif ~isempty(d)
        sinr=10*log10(mean([d.Rates.CommonSINR(:,u) d.Rates.PrivateSINR(:,u)]));
        sinr(~z.ActiveStreams([1 u+1]))=NaN;
    end
    if isfield(y,'Sounding'), snr=mean(y.Sounding.TrainingSNRdB); end
    if isfield(z,'PhysicalCSI') && ~isempty(z.PhysicalCSI)
        snr=10*log10(mean(abs(z.PhysicalCSI.H(:)).^2)/z.PhysicalCSI.Noise);
    end
    if isfield(z,'DataLTF') && ~isempty(z.DataLTF)
        if numel(lines)<8, lines(8)="DATA LTF, дБ"; end
        m=z.DataLTF;
        lines(8)=lines(8)+sprintf('   UE%d SINR C/P %s   SIR P %.1f   INR %.1f', ...
            u,mat2str(round(m.SINRdB,1)),m.PrivateSIRdB,m.MUIINRdB);
    end
    lines(u+4)=sprintf(['UE%d BS %s  CRC %s  DD-EVM%% %s  LTF SNR %.1f  CSI SINR %s дБ  ' ...
        'пилоты %d  CFO %.1f Гц  φ %.3g рад  наклон %.3g рад/тон'],u,text,label(report.State), ...
        mat2str(100*report.EVM,3),snr,mat2str(sinr,3),nnz(z.UsablePilots),z.CFOHz, ...
        mean(z.PilotPhaseRadians),mean(z.PilotSlopeRadiansPerCarrier));
    if isempty(z.SIC), continue; end
    if isfield(z.SIC,'CommonIterations')
        lines(u+4)=lines(u+4)+"   LDPC ит. "+mat2str(z.SIC.CommonIterations)+"/"+mat2str(z.SIC.PrivateIterations);
    end
    pts={z.SIC.CommonEqualized,z.SIC.PrivateBeforeSIC,z.SIC.PrivateEqualized};
    for k=find(z.ActiveStreams([1 u+1 u+1]))
        a=ax(u,k); v=pts{k}(:);
        if isempty(v)
            title(a,"UE"+u+"   Private пропущен");
            continue
        end
        plot(a,real(v),imag(v),'.','MarkerSize',5); axis(a,'equal'); grid(a,'on');
        title(a,"UE"+u+"   "+names(k));
    end
end
end

function s=label(v)
items=["выкл","NACK","ACK","?"]; v(isnan(v))=3; s=join(items(v+1),"/");
end
