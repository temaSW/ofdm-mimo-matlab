function root = setup()
%SETUP Add project source and experiments to this MATLAB session only.
root = fileparts(mfilename('fullpath'));
addpath(fullfile(root, 'src'), fullfile(root, 'experiments'));
end
