function fig = plotDiagnostics(output, cfg, options)
%PLOT Inspect acquisition, constellation, channel and pilot tracking.
arguments
    output (1,1) struct
    cfg (1,1) struct
    options.Visible (1,1) string = "on"
end
fig = figure('Name',"OFDM bench: "+string(cfg.Mode), 'Color','w', ...
    'Visible',options.Visible, 'Position',[100,100,1200,760]);
tiledlayout(fig,2,3,'TileSpacing','compact');
nexttile;
plot((0:numel(output.iq)-1)/cfg.SampleRateHz*1e3,abs(output.iq));
xlabel('Time (ms)'); ylabel('|IQ|'); title('Received envelope'); grid on;
nexttile;
plot(output.decoded.AcquisitionMetric); hold on;
yline(cfg.DetectionThreshold,'--'); xlabel('Sample'); title('STF acquisition'); grid on;
nexttile;
if isempty(output.decoded.Frames)
    axis off;
    text(0,0.5,'No complete frame acquired. Inspect RX level and STF metric.');
    sgtitle('OFDM: synchronization not acquired');
    return;
end
symbols = cat(2,output.decoded.Frames.Symbols);
plot(real(symbols(:)),imag(symbols(:)),'.','MarkerSize',3); axis equal;
xlim([-1.5,1.5]); ylim([-1.5,1.5]); grid on;
xlabel('I'); ylabel('Q'); title(sprintf('QPSK: BER %.3g; EVM %.2f%%', ...
    output.metrics.BER, output.metrics.EVMPercent));
frame = output.decoded.Frames(1);
nexttile; plot(cfg.ActiveCarriers,20*log10(abs(frame.Channel))); grid on;
xlabel('Subcarrier'); ylabel('Gain (dB, relative)'); title('LTF channel estimate');
nexttile; plot(unwrap(frame.PilotPhaseRadians)); grid on;
xlabel('OFDM symbol'); ylabel('Phase (rad)'); title('Pilot common phase tracking');
nexttile; plot(frame.TimingErrorSamples+frame.TimingShiftSamples); grid on;
xlabel('OFDM symbol'); ylabel('Delay drift (samples)'); title('Pilot timing tracking');
sgtitle(sprintf('%s | %d frames | CFO %.1f Hz | Fs %.3f MHz', ...
    upper(cfg.Mode), output.metrics.Frames, output.metrics.MeanCFOHz,cfg.SampleRateHz/1e6));
end
