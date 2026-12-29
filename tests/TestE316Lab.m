classdef TestE316Lab < matlab.unittest.TestCase
    %TESTE316LAB Exercise viewer setup without USB, workers or RF.
    methods (Test)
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

function [file,cfg] = makeProfile(t)
tmp = t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
file = fullfile(string(tmp.Folder),"профиль E316.mat");
cfg = sdr.ofdm.muFastThreeRadioConfig(QualificationArtifact=fullfile(string(tmp.Folder),"tail.mat"));
cfg.Mode = "pluto";
save(file,'cfg')
end
