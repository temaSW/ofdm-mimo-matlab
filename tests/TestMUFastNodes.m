classdef TestMUFastNodes < matlab.unittest.TestCase
    methods (Test)
        function defaultResolvesCurrentIDsWithoutHardware(testCase)
            cfg = sdr.ofdm.muFastConfig();
            nodes = sdr.ofdm.muFastNodes(cfg);
            testCase.verifyEqual(nodes.Topology,"paired");
            testCase.verifyEqual([nodes.UEs.UEID],[1 2]);
            testCase.verifyEqual([nodes.UEs.OwnerID],["uepair" "uepair"]);
            testCase.verifyEqual([nodes.UEs.RXChannel],[1 2]);
            testCase.verifyEqual(nodes.Devices(1).RadioID,cfg.Radio.RadioID);
            testCase.verifyEqual(nodes.Devices(2).RadioID,cfg.PeerRadioID);
            cfg.PeerRadioID = "sn:replacement";
            nodes = sdr.ofdm.muFastNodes(cfg);
            testCase.verifyEqual(nodes.Devices(2).RadioID,"sn:replacement");
        end
        function independentDevicesReusePhysicalChannelOne(testCase)
            cfg = independentConfig();
            nodes = sdr.ofdm.muFastNodes(cfg);
            testCase.verifyEqual(nodes.Topology,"independent");
            testCase.verifyEqual([nodes.UEs.RXChannel],[1 1]);
            testCase.verifyEqual([nodes.UEs.TXChannel],[1 1]);
            testCase.verifyEqual(nodes.Devices(2).UEIDs,1);
            testCase.verifyEqual(nodes.Devices(3).UEIDs,2);
            testCase.verifyEqual(nodes.Devices(3).RXChannels,1);
        end
        function normalizedPlanCanBeValidatedAgain(testCase)
            cfg = independentConfig();
            cfg.Fast.Nodes = sdr.ofdm.muFastNodes(cfg);
            testCase.verifyEqual(sdr.ofdm.muFastNodes(cfg),cfg.Fast.Nodes);
        end
        function physicalChannelsAreSortedSeparatelyFromUEOrder(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.Nodes = sdr.ofdm.muFastNodes(cfg);
            cfg.Fast.Nodes.UEs(1).RXChannel = 2; cfg.Fast.Nodes.UEs(2).RXChannel = 1;
            cfg.Fast.Nodes.UEs = cfg.Fast.Nodes.UEs([2 1]);
            nodes = sdr.ofdm.muFastNodes(cfg);
            testCase.verifyEqual([nodes.UEs.UEID],[1 2]);
            testCase.verifyEqual([nodes.UEs.RXChannel],[2 1]);
            testCase.verifyEqual(nodes.Devices(2).RXChannels,[1 2]);
        end
        function rejectsTwoOwnersOfSameSerial(testCase)
            cfg = independentConfig();
            cfg.Fast.Nodes.Devices(3).RadioID = upper(cfg.Fast.Nodes.Devices(2).RadioID);
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsDuplicateOwnerIDs(testCase)
            cfg = independentConfig(); cfg.Fast.Nodes.Devices(3).OwnerID = "ue1";
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsBSUsedAsUE(testCase)
            cfg = independentConfig(); cfg.Fast.Nodes.UEs(1).OwnerID = "bs";
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsUnknownOwnerOrMissingUE(testCase)
            cfg = independentConfig(); cfg.Fast.Nodes.UEs(2).OwnerID = "absent";
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
            cfg = independentConfig(); cfg.Fast.Nodes.UEs(2).UEID = 1;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsSharedPhysicalRXOrTXChannel(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.Nodes = sdr.ofdm.muFastNodes(cfg);
            cfg.Fast.Nodes.UEs(2).RXChannel = 1;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.Nodes = sdr.ofdm.muFastNodes(cfg);
            cfg.Fast.Nodes.UEs(2).TXChannel = 1;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsUnboundOrInvalidChannels(testCase)
            cfg = independentConfig(); cfg.Fast.Nodes.Devices(3).RadioID = "usb:0";
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
            cfg = independentConfig(); cfg.Fast.Nodes.UEs(2).RXChannel = 0;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
            cfg = independentConfig(); cfg.Fast.Nodes.UEs(2).TXChannel = NaN;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
        function rejectsUnusedOrMalformedPlan(testCase)
            cfg = independentConfig();
            cfg.Fast.Nodes.UEs(2).OwnerID = "ue1";
            cfg.Fast.Nodes.UEs(2).RXChannel = 2; cfg.Fast.Nodes.UEs(2).TXChannel = 2;
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
            cfg.Fast.Nodes = struct('Devices',[]);
            testCase.verifyError(@()sdr.ofdm.muFastNodes(cfg),'sdr:ofdm:MUFastNodes');
        end
    end
end

function cfg = independentConfig()
cfg = sdr.ofdm.muFastConfig();
cfg.Fast.Nodes = struct('BSOwnerID',"bs", ...
    'Devices',struct('OwnerID',{"bs","ue1","ue2"}, ...
    'RadioID',{cfg.Radio.RadioID,cfg.PeerRadioID,"sn:additional"}), ...
    'UEs',struct('UEID',{1,2},'OwnerID',{"ue1","ue2"}, ...
    'RXChannel',{1,1},'TXChannel',{1,1}));
end
