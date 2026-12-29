function report = checkConfig(cfg,options)
%CHECKCONFIG Explain waveform/radio inconsistencies without touching SDR.
arguments
    cfg (1,1) struct
    options.Backend (1,1) string = "native"
end
report = struct('Valid',false,'Errors',strings(0,1),'Warnings',strings(0,1), ...
    'Derived',struct());
check(@()sdr.ofdm.validateNumerology(cfg),"OFDM");
check(@()validateattributes(cfg.SampleRateHz,{'numeric'},{'scalar','real','finite','positive'}),"Fs OFDM");
check(@()assert(cfg.Radio.SampleRateHz==cfg.SampleRateHz,'Fs OFDM и Radio.SampleRateHz должны совпадать.'),"Fs");
assert(any(options.Backend==["native","legacy","native-cyclic"]), ...
    'sdr:ofdm:ConfigBackend','Select native, legacy or native-cyclic validation.');
if any(options.Backend==["native","native-cyclic"])
    check(@radioPlan,"Pluto / фильтры");
elseif isfield(cfg.Radio,'RFBandwidthHz')
    report.Errors(end+1) = "Legacy live GUI не поддерживает явную RF-полосу: используйте native или cfg без RFBandwidthHz.";
end
if options.Backend=="legacy" && isfield(cfg.Radio,'RateConversion') && string(cfg.Radio.RateConversion)=="pluto"
    report.Errors(end+1) = "Аппаратная передискретизация поддерживается только native backend.";
end
check(@radioLevels,"Радио");
check(@()sdr.txLevelPlan(cfg.Radio),"Уровень TX");
check(@()sdr.ofdm.addressControl(struct('Type',1),cfg),"Адреса");
if isfield(cfg,'PayloadScrambling')
    check(@()validateattributes(cfg.PayloadScrambling,{'logical'},{'scalar'}),"Скремблер");
end
if isfield(cfg,'DataAddressing')
    check(@()validateattributes(cfg.DataAddressing,{'logical'},{'scalar'}),"Адреса DATA");
end
if isempty(report.Errors)
    ref = sdr.ofdm.training(cfg);
    spacing = cfg.SampleRateHz/cfg.Nfft;
    occupied = (2*max(abs(cfg.ActiveCarriers))+1)*spacing;
    factor = sdr.plutoHostFactor(cfg.Radio);
    block = 32768*factor;
    if isfield(cfg,'StreamBlockSamples'), block = cfg.StreamBlockSamples; end
    control = sdr.ofdm.controlConfig(cfg);
    controlRef = sdr.ofdm.training(control);
    required = factor*(ref.FrameLength+controlRef.FrameLength+2*cfg.GuardSamples+64);
    report.Derived = struct('CarrierSpacingHz',spacing,'OccupiedBandwidthHz',occupied, ...
        'HardwareSampleRateHz',cfg.SampleRateHz*factor,'CyclicPrefixSeconds',cfg.CyclicPrefix/cfg.SampleRateHz, ...
        'SymbolSeconds',ref.SymbolLength/cfg.SampleRateHz,'FrameSeconds',ref.FrameLength/cfg.SampleRateHz, ...
        'DataCarriers',numel(ref.DataBins),'MinimumHardwareBlockSamples',required, ...
        'HostFIRCutoffHz',cfg.SampleRateHz/2,'BlockSeconds',block/(cfg.SampleRateHz*factor));
    if block<required
        report.Errors(end+1) = sprintf('Блок IQ слишком мал: нужно не менее %d логических отсчётов для HEADER + DATA.',ceil(required/factor));
    end
    if ~isfinite(block) || block<8192 || block>1048576 || mod(block,2)~=0 || ...
            mod(block/factor,2)~=0 || ...
            block/factor<8192 || block/factor>262144
        report.Errors(end+1) = "Блок IQ: 8192–262144 чётных логических отсчётов, не более 1048576 аппаратных.";
    end
    addressBits = 8*double(isfield(cfg,'DataAddressing') && cfg.DataAddressing);
    if numel(ref.DataBins)*cfg.NumDataSymbols<=32+addressBits
        report.Errors(end+1) = "DATA BPSK должен вмещать sequence, адреса (если включены), CRC16 и полезные данные: увеличьте число несущих или символов.";
    end
    if cfg.Radio.OversamplingFactor==1
        report.Warnings(end+1) = "OS=1: нет хостового FIR-передискретизатора; края OFDM могут ослабляться фильтрами Pluto.";
    end
    if isfield(cfg.Radio,'RFBandwidthHz')
        bandwidth = cfg.Radio.RFBandwidthHz;
    else
        bandwidth = 1.6*cfg.SampleRateHz;
    end
    report.Derived.RFBandwidthHz = bandwidth;
    if isfield(cfg.Radio,'RateConversion') && string(cfg.Radio.RateConversion)=="pluto"
        report.Derived.InternalSampleRateHz = cfg.SampleRateHz*cfg.Radio.OversamplingFactor;
        if occupied>0.84*cfg.SampleRateHz
            report.Errors(end+1) = "Pluto FIR: полоса OFDM должна быть ≤0,84 × Fs OFDM; уменьшите число активных несущих.";
        end
    end
    if spacing<15625
        report.Warnings(end+1) = sprintf(['SCS %.3f kHz ниже проверенных 15,625 kHz. ' ...
            'Снижение Fs при увеличении FFT меняет RF-условия; качество этого профиля не подтверждено.'],spacing/1e3);
    end
    report.Derived.FullDuplexBytesPerSecond = cfg.SampleRateHz*factor*8;
    report.Derived.USBReceiveBytesPerSecond = cfg.SampleRateHz*factor*4;
    report.Derived.TransmitRepeatedOnDevice = options.Backend=="native-cyclic";
    if options.Backend=="native" && report.Derived.FullDuplexBytesPerSecond>60e6
        report.Errors(end+1) = sprintf(['TX + RX требуют %.2f MB/s IQ, выше даже теоретического ' ...
            'предела USB 2.0 60 MB/s. Уменьшите Fs OFDM; в host также помогает снижение OS или перенос FIR в Pluto.'], ...
            report.Derived.FullDuplexBytesPerSecond/1e6);
    elseif options.Backend=="native" && cfg.SampleRateHz*factor>4e6
        report.Warnings(end+1) = "Fs SDR выше проверенных 4 MS/s: устойчивость USB/PHY не подтверждена; предел USB с накладными расходами ниже 60 MB/s.";
    end
    if any(options.Backend==["native","native-cyclic"]) && bandwidth<occupied
        report.Errors(end+1) = "RF-полоса Pluto уже полосы OFDM: крайние несущие будут отфильтрованы.";
    elseif any(options.Backend==["native","native-cyclic"]) && bandwidth<1.2*occupied
        report.Warnings(end+1) = "Малый запас RF-полосы над OFDM: возможен спад АЧХ на крайних несущих.";
    end
    if occupied>0.9*cfg.SampleRateHz
        report.Warnings(end+1) = "Активные несущие близки к границе Найквиста и переходной полосе хостового FIR.";
    end
    if ref.FrameLength/cfg.SampleRateHz>0.2
        report.Warnings(end+1) = "Длинный кадр: длительность цикла может приблизиться к таймауту ACM.";
    end
    if cfg.Radio.CenterFrequencyHz-occupied/2<2.4e9 || cfg.Radio.CenterFrequencyHz+occupied/2>2.5e9
        if string(cfg.Radio.Connection)=="antennas"
            report.Warnings(end+1) = "Текущие антенны заявлены для 2,4 GHz; согласование на выбранной частоте не проверено.";
        end
    end
end
report.Valid = isempty(report.Errors);
    function check(action,label)
        try
            action();
        catch exception
            report.Errors(end+1) = label+": "+string(exception.message);
        end
    end
    function radioPlan()
        plan = sdr.plutoRatePlan(cfg.Radio);
        if isfield(plan,'Warnings'), report.Warnings = [report.Warnings;string(plan.Warnings(:))]; end
    end
    function radioLevels()
        r = cfg.Radio;
        validateattributes(r.CenterFrequencyHz,{'numeric'},{'scalar','finite','>=',325e6,'<=',3.8e9});
        validateattributes(r.TxGainDb,{'numeric'},{'scalar','finite','>=',-89.75,'<=',0});
        assert(mod(r.TxGainDb*4,1)==0,'Шаг TX gain должен быть 0,25 dB.');
        assert(any(string(r.RxGainSource)==["Manual","AGC Slow Attack","AGC Fast Attack"]),'Неизвестный режим АРУ.');
        if string(r.RxGainSource)=="Manual"
            low = -3; high = 71;
            if r.CenterFrequencyHz<1.3e9, low = -1; high = 73; end
            validateattributes(r.RxGainDb,{'numeric'},{'scalar','finite','integer','>=',low,'<=',high});
        end
        validateattributes(r.PeakAmplitude,{'numeric'},{'scalar','finite','positive','<=',0.8});
        assert(any(string(r.Connection)==["cable","antennas"]),'Выберите физическую схему cable или antennas.');
        if string(r.Connection)=="cable"
            assert(r.TxGainDb<=-40 && r.PeakAmplitude<=0.2, ...
                'Для прямого кабеля TX gain ≤ −40 dB и цифровой пик ≤ 0,2.');
        end
        assert(strlength(string(r.RadioID))>0,'RadioID не должен быть пустым.');
    end
end
