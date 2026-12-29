function [present,start,state,probe] = muFastPreamblePresent(iq,cfg,state,removed)
%MUFASTPREAMBLEPRESENT Default STF/CFO/LTF gate with explicit legacy LTF mode.
% Explicit legacy mode uses five frequency hypotheses over the CFO range, without
% treating high autocorrelation from an unmodulated carrier as a packet.
% Optional state follows the append/scan/trim pattern of MIMOStreamDecoder.
% It belongs to one scalar IQ window. Pass removed leading samples on trim;
% discard state when replacing/clearing IQ, even if its length is unchanged.
mode="stf";
if isfield(cfg,'Fast') && isfield(cfg.Fast,'PreambleDetector')
    mode=string(cfg.Fast.PreambleDetector);
end
assert(isscalar(mode) && any(mode==["ltf","stf"]), ...
    'sdr:ofdm:MUPreambleDetector','Choose stf or legacy ltf.');
if mode=="stf"
    if nargin<3, state=[]; end
    if nargin<4, removed=0; end
    if nargout>3
        [present,start,state,probe]=sdr.ofdm.muFastSTFPreamblePresent(iq,cfg,state,removed);
    else
        [present,start,state]=sdr.ofdm.muFastSTFPreamblePresent(iq,cfg,state,removed);
    end
    return;
end
probe=[];
if nargin>=3 || nargout>=3
    if nargin<3, state=[]; end
    if nargin<4, removed=0; end
    if isstruct(state) && isfield(state,'STFKey'), state=[]; removed=0; end
    [present,start,state]=incremental(iq,cfg,state,removed);
    return;
end
state=[];
ref = sdr.ofdm.training(cfg); n = cfg.Nfft;
present = false; start = 1;
if numel(iq)<n, return; end
energy = conv(abs(iq).^2,ones(n,1),'valid');
if max(energy)<eps, return; end
for cfo = [0 -24000 -8000 8000 24000]
    template = ref.Long.*exp(1j*2*pi*cfo/cfg.SampleRateHz*(0:n-1).');
    score = abs(conv(iq,conj(flipud(template)),'valid')).^2 ...
        ./max(energy*sum(abs(template).^2),eps);
    first = find(score>.25,1,'first');
    if ~isempty(first)
        present = true;
        start = max(1,first-numel(ref.Short)-cfg.LongPrefix-2*cfg.Nfft);
        return;
    end
end
end

function [present,start,state]=incremental(iq,cfg,state,removed)
ref=sdr.ofdm.training(cfg); n=cfg.Nfft;
key={ref.Long,cfg.SampleRateHz,numel(ref.Short),cfg.LongPrefix};
if isempty(state) || ~isequaln(state.Key,key) || removed>state.InputSamples ...
        || numel(iq)<state.InputSamples-removed
    state=struct('Key',{key},'InputSamples',0,'ScanSample',1, ...
        'Energy',zeros(0,1),'Candidates',{cell(1,5)}, ...
        'Filters',complex(zeros(n,5)),'TemplateEnergy',zeros(1,5),'LastScanSamples',0);
    frequencies=[0 -24000 -8000 8000 24000];
    for k=1:5
        template=ref.Long.*exp(1j*2*pi*frequencies(k)/cfg.SampleRateHz*(0:n-1).');
        state.Filters(:,k)=conj(flipud(template));
        state.TemplateEnergy(k)=sum(abs(template).^2);
    end
elseif removed>0
    state.ScanSample=max(1,state.ScanSample-removed);
    state.Energy(1:min(removed,numel(state.Energy)))=[];
    for k=1:5
        candidates=state.Candidates{k}-removed;
        state.Candidates{k}=candidates(candidates>=1);
    end
end
present=false; start=1; state.LastScanSamples=0;
first=state.ScanSample; last=numel(iq)-n+1;
if first<=last
    % The slice retains n-1 old samples for windows crossing the block edge.
    values=iq(first:end);
    energy=conv(abs(values).^2,ones(n,1),'valid');
    state.Energy=[state.Energy;energy];
    for k=1:5
        score=abs(conv(values,state.Filters(:,k),'valid')).^2 ...
            ./max(energy*state.TemplateEnergy(k),eps);
        candidates=find(score>.25)+first-1;
        state.Candidates{k}=[state.Candidates{k};candidates];
    end
    state.ScanSample=last+1; state.LastScanSamples=last-first+1;
end
state.InputSamples=numel(iq);
% Keep even weak candidates: a later append can open the global energy gate.
if isempty(state.Energy) || max(state.Energy)<eps, return; end
for k=1:5
    if isempty(state.Candidates{k}), continue; end
    present=true;
    start=max(1,state.Candidates{k}(1)-numel(ref.Short)-cfg.LongPrefix-2*cfg.Nfft);
    return;
end
end
