function payload = radioIndicatorScript(seconds)
%RADIOINDICATORSCRIPT Bounded LED-only shell program with short console lines.
validateattributes(seconds,{'double'},{'scalar','real','finite','integer','>=',1,'<=',30});
lines = {
    'led=/sys/class/leds/led0:green'
    '[ -r "$led/trigger" ] && [ -w "$led/trigger" ] || { echo SDRLED_ERROR; exit 1; }'
    'old=$(sed -n ''s/.*\[\([^]]*\)\].*/\1/p'' "$led/trigger")'
    'brightness=$(cat "$led/brightness")'
    'on=$(cat "$led/delay_on" 2>/dev/null)'
    'off=$(cat "$led/delay_off" 2>/dev/null)'
    '[ -n "$old" ] || { echo SDRLED_ERROR; exit 1; }'
    'restore() {'
    '  echo none > "$led/trigger"'
    '  echo "$brightness" > "$led/brightness"'
    '  echo "$old" > "$led/trigger"'
    '  if [ "$old" = timer ]; then'
    '    echo "$on" > "$led/delay_on"'
    '    echo "$off" > "$led/delay_off"'
    '  fi'
    '  current=$(sed -n ''s/.*\[\([^]]*\)\].*/\1/p'' "$led/trigger")'
    '  echo "SDRLED_RESTORED:$current"'
    '}'
    'trap restore EXIT'
    'trap ''exit 1'' HUP INT TERM'
    'echo "SDRLED_PREVIOUS:$old"'
    'echo none > "$led/trigger" && echo 0 > "$led/brightness" || exit 1'
    'echo "SDRLED_LEVEL:$(cat "$led/brightness")"'
    'echo SDRLED_STARTED'
    'i=0'
    ['while [ "$i" -lt ' num2str(seconds) ' ]; do']
    '  if [ "$((i % 2))" -eq 0 ]; then echo 1 > "$led/brightness"'
    '  else echo 0 > "$led/brightness"; fi'
    '  echo "SDRLED_LEVEL:$(cat "$led/brightness")"'
    '  echo "SDRLED_GPIO:$(grep ''led0:green'' /sys/kernel/debug/gpio 2>/dev/null)"'
    '  sleep 1'
    '  i=$((i+1))'
    'done'
    };
% BusyBox interactive command editing can truncate one long command. A quoted
% here-document keeps every input line short and prevents parent expansion.
payload = strjoin([{'sh <<''SDR_LED_SCRIPT'''};lines;{'SDR_LED_SCRIPT'}],char(13));
payload = [payload char(13)];
end
