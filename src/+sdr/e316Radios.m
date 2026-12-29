function ids = e316Radios(mode,registered)
%E316RADIOS Match only the fixed BS, UE1 and UE2 in the Windows USB cache.
% Registry entries can outlive a connection. Only Start opens the radios.
if nargin<2
    hive = Microsoft.Win32.RegistryKey.OpenBaseKey( ...
        Microsoft.Win32.RegistryHive.LocalMachine,Microsoft.Win32.RegistryView.Registry64);
    closeHive = onCleanup(@()hive.Dispose());
    key = hive.OpenSubKey('SYSTEM\CurrentControlSet\Enum\USB\VID_0456&PID_B673');
    registered = {};
    if ~isempty(key)
        closeKey = onCleanup(@()key.Dispose());
        entries = key.GetSubKeyNames();
        registered = cell(1,entries.Length);
        for k = 1:numel(registered), registered{k} = char(entries(k)); end
    end
end
expected = {'7179fe13421e1d924534ef0e0a7125520fb7ccbeb0fb627f9c0df7543ac78c7a', ...
    '55c4502e123942e5cfe1478c1e3389d0ad19dbd43f2fd1cd11b6476dc776ba38', ...
    'c624f9f435c6a42a1bbbcebc6c78a5aaf7e078f95b80f573cf1d3742ec802f1f'};
ids = {'','',''};
for k = 1:numel(registered)
    serial = lower(registered{k});
    if isempty(regexp(serial,'^[0-9a-f]{16}$','once')), continue; end
    id = ['sn:' serial];
    role = find(strcmp(expected,sdr.e316Digest(uint8(id))),1);
    if ~isempty(role), ids{role} = id; end
end
required = 3;
if strcmp(mode,'ofdm'), required = 1;
elseif any(strcmp(mode,{'fdd','mimo'})), required = 2;
end
assert(~any(cellfun(@isempty,ids(1:required))),'sdr:LabRadios', ...
    'Подключите платы стенда E316 к этому ПК и повторите запуск.');
end
