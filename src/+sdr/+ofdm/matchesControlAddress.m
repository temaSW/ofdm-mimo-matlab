function valid = matchesControlAddress(packet,cfg)
%MATCHESCONTROLADDRESS Check both endpoints before using header or feedback.
expected = sdr.ofdm.addressControl(packet,cfg);
valid = packet.SourceAddress==expected.SourceAddress && ...
    packet.DestinationAddress==expected.DestinationAddress;
end
