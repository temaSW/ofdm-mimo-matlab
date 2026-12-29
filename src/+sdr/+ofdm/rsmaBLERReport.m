function report=rsmaBLERReport(result)
%RSMABLERREPORT Plot the saved single-stream sweep without re-running LDPC.
cfg=result.config; curves=result.output.Curves; metrics=result.output.metrics;
M=[curves.M].'; R=[curves.Rate].'; n=numel(curves);
summary=table(M,R,[curves.TransportBits].',[curves.UsefulBits].', ...
    [curves.UsefulBits].'/(cfg.Symbols*cfg.Tones),[curves.BaseGraph].', ...
    [curves.CodeBlocks].',[curves.ThresholdDB].',[curves.FineThresholdDB].', ...
    'VariableNames',{'M','R','TransportBits','UsefulBits','NetBitsPerRE', ...
    'BaseGraph','CodeBlocks','CoarseEsN0dB','FineEsN0dB'});
summary.TargetBLER=repmat(cfg.TargetBLER,n,1);
measurements=cell(n,1);
for i=1:n
    t=[curves(i).Points;curves(i).Fine];
    t.Fine=(1:height(t)).'>height(curves(i).Points);
    t.M=repmat(M(i),height(t),1); t.R=repmat(R(i),height(t),1);
    measurements{i}=movevars(t,{'M','R','Fine'},'Before',1);
end
points=vertcat(measurements{:});
% Budget for one fixed-size point per curve, or three points in a bracket.
p=[.1;.01;.001]; required=ceil(cfg.GoalErrors./p);
used=min(cfg.MaxBlocks,required);
onePointHours=required*n/(3600*metrics.BlocksPerSecond);
timing=table(p,required,onePointHours,3*onePointHours,used,used.*p, ...
    3*used*n/(3600*metrics.BlocksPerSecond),'VariableNames', ...
    {'TargetBLER','RequiredBlocks','OnePointHours','ThreePointHours', ...
    'CappedBlocks','ExpectedErrorsAtCap','CappedThreePointHours'});
report=struct('Summary',summary,'Points',points,'Timing',timing);
if strlength(result.artifactPath)==0, return; end
[folder,stem]=fileparts(result.artifactPath);
prefix=fullfile(folder,stem);
writetable(points,prefix+"_points.csv");
writetable(summary,prefix+"_thresholds.csv");
writetable(timing,prefix+"_time.csv");
fig=figure('Visible','off','Color','white','Position',[30 30 1570 890]);
cleanup=onCleanup(@()close(fig)); %#ok<NASGU>
cols=min(3,numel(cfg.Orders));
tiles=tiledlayout(fig,ceil(numel(cfg.Orders)/cols),cols,'TileSpacing','compact','Padding','compact');
map=turbo(27); colormap(fig,map);
orders=unique(M).';
names=["BPSK","QPSK","16-QAM","64-QAM","256-QAM","1024-QAM"];
for order=orders
    ax=nexttile(tiles); hold(ax,'on'); ax.YScale='log';
    for i=find(M==order).'
        t=curves(i).Points;
        color=map(round(32*R(i))-3,:);
        y=t.BLER; y(y==0)=NaN;
        plot(ax,t.EsN0dB,y,'-o','Color',color,'MarkerSize',2,'LineWidth',1.1);
        f=curves(i).Fine;
        if ~isempty(f)
            plot(ax,f.EsN0dB,f.BLER,'d','Color',color,'MarkerFaceColor',color);
        end
    end
    yline(ax,cfg.TargetBLER,'--','Color',[.2 .2 .2]);
    grid(ax,'on'); ax.YMinorGrid='off'; ax.FontSize=10;
    ylim(ax,[min([.005 cfg.TargetBLER/2 .8*min(points.BLER(points.BLER>0))]) 1.1]);
    clim(ax,[3.5 30.5]);
    title(ax,names(order==[2 4 16 64 256 1024]));
end
cb=colorbar(ax); cb.Layout.Tile='east'; cb.Ticks=[4 8 12 16 20 24 28 30];
cb.TickLabels=string(cb.Ticks)+"/32"; cb.Label.String='R';
title(tiles,sprintf('NR LDPC   |   AWGN   |   %d × %d   |   %d СКК',cfg.Symbols,cfg.Tones,n));
xlabel(tiles,'E_s/N_0, дБ'); ylabel(tiles,'BLER');
exportgraphics(fig,prefix+".png",'Resolution',135);
if numel(orders)<2, return; end
fig2=figure('Visible','off','Color','white','Position',[30 30 1100 560]);
cleanup2=onCleanup(@()close(fig2)); %#ok<NASGU>
ax=axes(fig2); hold(ax,'on'); grid(ax,'on');
if cfg.Refine
    levels=summary.FineEsN0dB;
    stage=sprintf('уточнено %d из %d',nnz(isfinite(levels)),n);
else
    levels=summary.CoarseEsN0dB;
    stage='обзорный расчёт';
end
for order=orders
    ix=find(M==order);
    [~,seq]=sort(R(ix)); ix=ix(seq);
    plot(ax,levels(ix),summary.NetBitsPerRE(ix),'-o', ...
        'LineWidth',1.4,'MarkerSize',4,'DisplayName',names(order==[2 4 16 64 256 1024]));
end
title(ax,sprintf('Порог BLER %.3g%%   |   %s',100*cfg.TargetBLER,stage));
xlabel(ax,'E_s/N_0, дБ'); ylabel(ax,'Полезные биты на позицию DATA');
legend(ax,'Location','northwest'); ax.FontSize=12;
exportgraphics(fig2,prefix+"_thresholds.png",'Resolution',135);
end
