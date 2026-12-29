function prompt = radioConsolePrompt(reply)
%RADIOCONSOLEPROMPT Classify only the last console line, ignoring old prompts.
clean = regexprep(string(reply),'\x1b\[[0-?]*[ -/]*[@-~]','');
lines = splitlines(strtrim(clean));
tail = strtrim(lines(end));
prompt = "pending";
if endsWith(tail,"#")
    prompt = "shell";
elseif endsWith(lower(tail),"login:")
    prompt = "login";
elseif endsWith(lower(tail),"password:")
    prompt = "password";
elseif tail==">"
    prompt = "continuation";
end
end
