function pair = fddConfig(senderSerial,receiverSerial,options)
%FDDCONFIG Explicit antenna pair; configuration alone never accesses hardware.
arguments
    senderSerial (1,1) string
    receiverSerial (1,1) string
    options.DataFrequencyHz (1,1) double = 2.482e9
    options.FeedbackFrequencyHz (1,1) double = 2.442e9
    options.Seconds (1,1) double = 20
    options.DataIntervalSeconds (1,1) double = 0.04
    options.FeedbackTimeoutSeconds (1,1) double = 0.25
end
assert(senderSerial~=receiverSerial,'sdr:FDDSerial','Two different serials are required.');
for serial = [senderSerial receiverSerial]
    assert(~isempty(regexp(serial,'^[0-9a-fA-F]+$','once')), ...
        'sdr:FDDSerial','Supply explicit hexadecimal serials without sn: prefix.');
end
validateattributes(options.Seconds,{'double'},{'scalar','finite','>=',1,'<=',3600});
validateattributes(options.DataIntervalSeconds,{'double'},{'scalar','finite','>=',0.04,'<=',1});
validateattributes(options.FeedbackTimeoutSeconds,{'double'},{'scalar','finite','>=',0.1,'<=',10});
assert(ceil(options.Seconds/options.DataIntervalSeconds)+16<=65536, ...
    'sdr:FDDSequenceLimit','Increase the DATA interval for this duration; sequence numbers must not wrap.');
assert(ceil(options.FeedbackTimeoutSeconds/options.DataIntervalSeconds)+2<=16, ...
    'sdr:FDDFeedbackWindow','The feedback tracking timeout exceeds the bounded window.');
for frequency = [options.DataFrequencyHz options.FeedbackFrequencyHz]
    validateattributes(frequency,{'double'},{'scalar','finite','>=',325e6,'<=',3.8e9});
end
assert(abs(options.DataFrequencyHz-options.FeedbackFrequencyHz)>=5e6, ...
    'sdr:FDDSpacing','FDD carriers must be separated by at least 5 MHz.');
cfg = sdr.ofdm.config("antennas");
defaults = sdr.ofdm.adaptiveConfig();
cfg.Adaptive = defaults.Adaptive;
cfg.Mode = "pluto";
cfg.Radio.RateConversion = "pluto";
cfg.Radio.Normalization = "rms";
cfg.Radio.RMSAmplitude = 0.12;
cfg.Radio.RFBandwidthHz = 1.6e6;
cfg.Testbed.DistanceMeters = NaN;
cfg.StreamSeconds = options.Seconds;
cfg.StreamFeedbackTimeoutSeconds = options.FeedbackTimeoutSeconds;
cfg.StreamPipelinedFeedback = true;
cfg.StreamDataIntervalSeconds = options.DataIntervalSeconds;
cfg.StreamFeedbackWindow = 16;
cfg.StreamFeedbackQueueBlocks = 32;
cfg.StreamRecordTimeline = true;
cfg.StreamBlockSamples = 32768;
cfg.StreamRxQueueBlocks = 32;
cfg.StreamBackend = "native";
cfg.StreamTraffic = "adaptive";
cfg.StreamRole = "sender";
cfg.Radio.RadioID = "sn:"+senderSerial;
cfg.Radio.TxFrequencyHz = options.DataFrequencyHz;
cfg.Radio.RxFrequencyHz = options.FeedbackFrequencyHz;
cfg.Radio.CenterFrequencyHz = cfg.Radio.RxFrequencyHz;
pair.Sender = cfg;
% Leave headroom for the nearby peer's BPSK feedback at the DATA sender.
pair.Sender.Radio.RxGainDb = 45;
cfg.StreamRole = "receiver";
% Keep the same 10 dB headroom at the DATA receiver for long antenna runs.
cfg.Radio.RxGainDb = 45;
cfg.Radio.RadioID = "sn:"+receiverSerial;
cfg.Radio.TxFrequencyHz = options.FeedbackFrequencyHz;
cfg.Radio.RxFrequencyHz = options.DataFrequencyHz;
cfg.Radio.CenterFrequencyHz = cfg.Radio.RxFrequencyHz;
pair.Receiver = cfg;
pair.Seconds = options.Seconds;
end
