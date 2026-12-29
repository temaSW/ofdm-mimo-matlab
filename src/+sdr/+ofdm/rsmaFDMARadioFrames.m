function [frames,cache]=rsmaFDMARadioFrames(bs,users,fs,latestOnly,cache,displayed)
%RSMAFDMARADIOFRAMES Join RF observations only by full token and DATA number.
frames={};
if nargin<4, latestOnly=false; end
if nargin<5 || isempty(cache), cache={{},{},{}}; end
if nargin<6, displayed=0; end
if ~isfield(bs,'History'), return; end
if latestOnly
    % Independent publishers can lead or lag by several DATA intervals.
    % Cache only viewer copies, never block the radio on a missing peer.
    if isempty(bs.History), return; end
    token=bs.History{end}.Token;
    if ~isempty(cache{1}) && ~isequal(cache{1}{end}.Token,token)
        cache={{},{},{}}; displayed=0;
    end
    nodes=[{bs} reshape(users,1,[])];
    for j=1:3
        if ~isfield(nodes{j},'History'), continue; end
        for k=1:numel(nodes{j}.History)
            x=nodes{j}.History{k};
            if ~isequal(x.Token,token), continue; end
            if isempty(cache{j}) || x.Sequence>cache{j}{end}.Sequence
                cache{j}{end+1}=x;
                cache{j}=cache{j}(max(1,end-7):end);
            end
        end
    end
    bs.History=cache{1};
    for u=1:2, users{u}=struct('History',{cache{u+1}}); end
end
indices=1:numel(bs.History);
if latestOnly, indices=fliplr(indices); end
for k=indices
    b=bs.History{k};
    if size(b.IQ,1)<512 || size(b.IQ,2)~=2, continue; end
    index=b.Totals.Cycles;
    if latestOnly && index<=displayed, return; end
    matches=cell(1,2);
    for u=1:2
        if ~isfield(users{u},'History'), continue; end
        for j=1:numel(users{u}.History)
            x=users{u}.History{j};
            if x.Sequence==b.Sequence && isequal(x.Token,b.Token)
                matches{u}=x;
                break
            end
        end
    end
    if latestOnly && any(cellfun(@isempty,matches)), continue; end
    v={struct('Index',index,'Sequence',b.Sequence,'Spectrum',sdr.ofdm.rsmaFDMASpectrum(b.IQ,fs))};
    for u=1:2
        f=sdr.ofdm.rsmaFDMASnapshot([],u,index,b.Sequence);
        f.Spectrum=nan(512,1);
        if ~isempty(matches{u})
            x=matches{u};
            if isfield(x,'Display')
                f=x.Display; f.Index=index;
            else
                f=sdr.ofdm.rsmaFDMASnapshot(x.Decoded,u,index,b.Sequence);
            end
            f.Spectrum=sdr.ofdm.rsmaFDMASpectrum(x.IQ,fs);
        end
        f.MissingSnapshot=isempty(matches{u});
        v{u+1}=f; %#ok<AGROW>
    end
    frames{end+1}=v; %#ok<AGROW>
    if latestOnly, return; end
end
end
