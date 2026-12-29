function [reports,cfo,branch,consumed,state,trace]=rsmaFDMAReceive(rx,c,control,centers,h,state)
%RSMAFDMARECEIVE Causal two-band receiver for one bounded feedback window.
% No access to actual CFO, delays, powers, or individual TX waveforms.
% Pass [] then the returned state to consume one or two blocks per call.
assert((c.Mode=="simulation" || sdr.ofdm.rsmaFDMAEnabled(c)) && size(rx,2)==2,'sdr:ofdm:RSMAFDMAModel','Expected two BS IQ branches.');
n=size(rx,1); fs=c.SampleRateHz;
control=sdr.ofdm.rsmaULControl(control,c);
if nargout>5, trace=cell(2,2); end
% Inspect four blocks first, then retry only missing bands on new blocks.
block=c.Fast.BlockSamples;
streaming=nargin==6;
pipeline=streaming && isfield(c.RSMA,'PendingULSequences');
% For the two Fs/4 bands, the even mixer phases coincide and the odd
% phases have opposite signs. The half-band FIR has one nonzero even tap.
shared=pipeline && mod(n,4)==0 && n>=block && isequal(centers,fs*[-.25 .25]) ...
    && numel(h)==97 && max(abs(h([1:2:47 51:2:97])))<1e-14;
if ~streaming || isempty(state)
    reports={[],[]}; cfo=nan(1,2); branch=[0 0];
    % Carry raw mixer input for the FIR overlap, not a decimated output tail.
    overlap=2*ceil((numel(h)-1)/2);
    zi=zeros(overlap,2,2);
    history={zeros(0,2),zeros(0,2)};
    gate=cell(2,2); offset=0;
else
    assert(state.Sequence==c.RSMA.Sequence && mod(state.Count,block)==0, ...
        'sdr:ofdm:FDMAState','Start a new state at the slot boundary.');
    reports=state.Reports; cfo=state.CFOHz; branch=state.Branch;
    zi=state.Zi; history=state.History; gate=state.Gate; offset=state.Count;
end
if streaming
    assert((n>0 && n<=block) || n==2*block,'sdr:ofdm:FDMABlock','Expected one or two BS blocks.');
    windows=offset+n;
else
    windows=[4*block:block:n-1 n];
end
last=offset;
for consumed=windows
    ix=last-offset+1:consumed-offset;
    if shared && mod(last,4)==0
        % Keep the same mixed FIR overlap as the general streaming path.
        phase=repmat([1;1j;-1;-1j],24,1);
        raw=[zi(:,:,1).*conj(phase);rx];
        zi(:,:,1)=rx(end-95:end,:).*phase;
        zi(:,:,2)=rx(end-95:end,:).*conj(phase);
        % Output at zero-based index 96+2k. Odd inputs 1+2k ... 95+2k.
        odd=raw(2:2:end-2,:);
        odd(2:2:end,:)=-odd(2:2:end,:);
        odd=1j*conv2(odd,reshape(h(2:2:end),[],1),'valid');
        even=raw(49:2:end-48,:)*h(49);
        even(2:2:end,:)=-even(2:2:end,:);
    else
        t=(last:consumed-1)'/fs;
    end
    for u=find(branch==0)
        if shared && mod(last,4)==0
            if u==1, chunk=even+odd; else, chunk=even-odd; end
        else
            % Block boundaries are even. Only every second FIR output enters the PHY.
            mixed=[zi(:,:,u);rx(ix,:).*exp(-2j*pi*centers(u)*t)];
            zi(:,:,u)=mixed(end-size(zi,1)+1:end,:);
            chunk=upfirdn(mixed,h,1,2);
            chunk=chunk(size(zi,1)/2+(1:ceil(numel(ix)/2)),:);
        end
        band=[history{u};chunk];
        history{u}=band(max(1,end-3*block/2+1):end,:);
        band=band(max(1,end-2*block+1):end,:);
        if pipeline && isempty(c.RSMA.PendingULSequences{u})
            gate(u,:)={[]};
            continue
        end
        if streaming && consumed<4*block && n>=block, continue; end
        [~,priority]=sort(sum(abs(band).^2,1),'descend');
        for b=priority
            y=band(:,b);
            if isfield(c.Fast,'RSMAFDMA')
                % Retain pending STF/LTF checks across the retained overlap.
                removed=0;
                if ~isempty(gate{u,b}), removed=numel(ix)/2; end
                [present,~,gate{u,b}]=sdr.ofdm.muFastPreamblePresent(y,control,gate{u,b},removed);
                if ~present, continue; end
                if pipeline && isfield(gate{u,b},'Confirmed') && ...
                        gate{u,b}.Confirmed(1)+2*control.Nfft-control.TimingBackoff+ ...
                        control.NumDataSymbols*(control.Nfft+control.CyclicPrefix)-1>numel(y)
                    % Retain the confirmation until the payload can fit.
                    continue
                end
            end
            frames=sdr.ofdm.receive(y,control);
            if nargout>5
                trace{u,1+(b~=priority(1))}=struct('Branch',b,'Frames',{frames.Frames});
            end
            for f=frames.Frames
                r=sdr.ofdm.rsmaFDMAReadFrame(f,c,u,control);
                if isempty(r), continue; end
                reports{u}=r; cfo(u)=f.CFOHz; branch(u)=b;
                break
            end
            if branch(u), break; end
        end
    end
    if all(branch), break; end
    last=consumed;
end
if nargout>4
    state=struct('Sequence',c.RSMA.Sequence,'Count',consumed,'Reports',{reports}, ...
        'CFOHz',cfo,'Branch',branch,'Zi',zi,'History',{history},'Gate',{gate});
end
end
