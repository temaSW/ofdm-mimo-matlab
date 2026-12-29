function buildHelpTab(parent)
%BUILDHELPTAB Read-only local parameter reference; never accesses SDR.
entries = sdr.ofdm.parameterHelp();
grid = uigridlayout(parent,[2 2]);
grid.RowHeight = {44,'1x'};
grid.ColumnWidth = {330,'1x'};
intro = uilabel(grid,'Text', ...
    'Выберите параметр или вопрос слева. Краткие подсказки также доступны при наведении на настройки.', ...
    'WordWrap','on');
intro.Layout.Column = [1 2];
topics = uilistbox(grid,'Items',{entries.Title}, ...
    'ItemsData',{entries.Key},'Value',entries(1).Key, ...
    'Tag','HelpTopics','Tooltip','Параметры OFDM, радио и ответы на частые вопросы.');
topics.Layout.Row = 2; topics.Layout.Column = 1;
text = uitextarea(grid,'Editable','off','FontSize',16,'Tag','HelpText');
text.Layout.Row = 2; text.Layout.Column = 2;
topics.ValueChangedFcn = @(~,~)showTopic();
showTopic();
    function showTopic()
        entry = entries(strcmp({entries.Key},topics.Value));
        text.Value = {entry.Title; ''; entry.Summary; ''; entry.Details};
    end
end
