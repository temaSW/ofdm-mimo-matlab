classdef TestE316Lab < matlab.unittest.TestCase
    %TESTE316LAB Exercise viewer setup without USB, workers or RF.
    methods (Test)
        function sharedKitWorksAcrossCleanExtractions(t)
            [root,local,cfg] = profileFolders(t);
            first = fullfile(root,'first');
            second = fullfile(root,'fresh ZIP');
            mkdir(first); mkdir(second);
            shared = fullfile(local,'ofdm-mimo-matlab','E316','e316.mat');
            mkdir(fileparts(shared));
            save(shared,'cfg')
            t.verifyEqual(sdr.e316Profile(first),shared);
            t.verifyEqual(sdr.e316Profile(second),shared);
            t.verifyFalse(isfolder(fullfile(second,'results')));

            portable = fullfile(second,'E316','e316.mat');
            mkdir(fileparts(portable));
            save(portable,'cfg')
            t.verifyEqual(sdr.e316Profile(second),portable);
            setenv('SDR_FDMA_PROFILE',shared);
            t.verifyEqual(sdr.e316Profile(second),shared);
        end

        function missingKitAndLegacyCheckout(t)
            [root,~,cfg] = profileFolders(t);
            t.verifyEmpty(sdr.e316Profile(root));
            legacy = fullfile(root,'профиль E316.mat');
            save(legacy,'cfg')
            mkdir(fullfile(root,'results'));
            writelines(string(legacy),fullfile(root,'results','e316.local.txt'),Encoding="UTF-8");
            t.verifyEqual(sdr.e316Profile(root),legacy);
        end

        function unrelatedUSBEntriesAreNeverAssigned(t)
            entries = {'not-a-radio','0000000000000001','0000000000000002'};
            for mode = ["ofdm","fdd","mimo","mu","rsma"]
                t.verifyError(@()sdr.e316Radios(char(mode),entries),'sdr:LabRadios');
            end
        end

        function corruptArchiveIsRejectedBeforeExtraction(t)
            tmp = t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            root = char(tmp.Folder);
            archive = fullfile(root,'broken.zip');
            writelines("invalid",archive);
            t.verifyError(@()sdr.e316Runtime(root,root,archive),'sdr:LabModule');
            t.verifyEmpty(dir(fullfile(root,'win64-*')));
        end

        function labUsesRoleAssignments(t)
            [file,cfg] = makeProfile(t);
            ids = [cfg.Fast.Nodes.Devices.RadioID];
            % Owner IDs, not the order of the device list, select the pair.
            cfg.Fast.Nodes.Devices = cfg.Fast.Nodes.Devices([3 1 2]);
            save(file,'cfg')
            app = ofdmLab("ofdm",Profile=file,Visible="off");
            cleanup = onCleanup(@()close(app.Figure));
            t.verifyFalse(app.Running);
            t.verifyEqual(app.Config.Radio.RadioID,ids(1));
            t.verifyEqual(app.Config.Radio.Connection,"antennas");
            clear cleanup

            app = ofdmLab("fdd",Profile=file,Visible="off");
            cleanup = onCleanup(@()close(app.Figure));
            t.verifyFalse(app.Running);
            t.verifyEqual(app.Config.Sender.Radio.RadioID,ids(1));
            t.verifyEqual(app.Config.Receiver.Radio.RadioID,ids(2));
            clear cleanup

            app = ofdmLab("mimo",Profile=file,Visible="off");
            cleanup = onCleanup(@()close(app.Figure));
            t.verifyFalse(app.Running);
            t.verifyEqual(app.Config.Mode,"pluto");
            t.verifyEqual(app.Config.Radio.RadioID,ids(1));
            t.verifyEqual(app.Config.PeerRadioID,ids(2));
        end

        function muKeepsQualification(t)
            [file,cfg] = makeProfile(t);
            app = ofdmLab("mu",Profile=file,Visible="off");
            t.addTeardown(@()close(app.Figure));
            t.verifyFalse(app.Running);
            t.verifyEqual(app.Config.Mode,"pluto");
            t.verifyEqual(app.Config.Fast.MaxSeconds,5);
            t.verifyEqual(app.Config.Fast.Nodes,cfg.Fast.Nodes);
            t.verifyEqual(app.Config.Fast.ULArbitration,cfg.Fast.ULArbitration);
            t.verifyEqual(app.Config.Fast.RuntimeRoot,fullfile(fileparts(file),"mu_runtime_libusb130"));
        end

        function rsmaOpensV10AndDoesNotChangeTheEnvironment(t)
            file = makeProfile(t);
            old = getenv('SDR_FDMA_PROFILE');
            t.addTeardown(@()setenv('SDR_FDMA_PROFILE',old));
            setenv('SDR_FDMA_PROFILE','');
            app = ofdmLab("rsma",Profile=file,Visible="off");
            t.addTeardown(@()close(app.Figure));
            t.verifyEqual(string(app.Mode.Value),"RF · 3 SDR");
            t.verifyEqual(app.Adaptation.Value,3);
            t.verifyEqual(string(app.Start.Text),"Старт RF");
            t.verifyEqual(string(app.Stop.Enable),"off");
            % No deployment in the fixture. The native runtime guard must remain.
            t.verifyError(@()app.RadioConfig(),'sdr:ofdm:FDMABackend');
            t.verifyEmpty(getenv('SDR_FDMA_PROFILE'));
        end

        function standaloneViewerStillOpensInIQ(t)
            app = ofdmRSMAFDMALive(ContinuousUE=true,Visible="off");
            t.addTeardown(@()close(app.Figure));
            t.verifyEqual(string(app.Mode.Value),"IQ-модель");
            t.verifyEqual(app.Adaptation.Value,1);
        end
    end
end

function [root,local,cfg] = profileFolders(t)
tmp = t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
root = char(tmp.Folder);
local = fullfile(root,'user settings');
oldLocal = getenv('LOCALAPPDATA');
oldProfile = getenv('SDR_FDMA_PROFILE');
t.addTeardown(@()setenv('LOCALAPPDATA',oldLocal));
t.addTeardown(@()setenv('SDR_FDMA_PROFILE',oldProfile));
setenv('LOCALAPPDATA',local);
setenv('SDR_FDMA_PROFILE','');
cfg = sdr.ofdm.muFastThreeRadioConfig();
end

function [file,cfg] = makeProfile(t)
tmp = t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
file = fullfile(string(tmp.Folder),"профиль E316.mat");
cfg = sdr.ofdm.muFastThreeRadioConfig(QualificationArtifact=fullfile(string(tmp.Folder),"tail.mat"));
cfg.Mode = "pluto";
save(file,'cfg')
end
