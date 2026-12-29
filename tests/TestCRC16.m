classdef TestCRC16 < matlab.unittest.TestCase
    methods (Test)
        function matchesLegacyForAllPacketLengths(testCase)
            source = RandStream('mt19937ar','Seed',317);
            lengths = [0 1 7 8 9 16 53 69 192 1520 3056 6128 9200 36848 147440];
            for count = lengths
                messages = {false(count,1),true(count,1), ...
                    logical(randi(source,[0 1],count,1))};
                for k = 1:numel(messages)
                    bits = messages{k};
                    expected = TestCRC16.legacyCRC(bits);
                    actual = sdr.ofdm.crc16(bits);
                    testCase.verifyEqual(actual,expected);
                    testCase.verifyTrue(sdr.ofdm.checkCRC16([bits;actual]));
                end
            end
        end
        function rejectsCorruptionAcrossMessageAndChecksum(testCase)
            source = RandStream('mt19937ar','Seed',9216);
            for count = [53 9200]
                bits = logical(randi(source,[0 1],count,1));
                codeword = [bits;TestCRC16.legacyCRC(bits)];
                positions = 1:numel(codeword);
                if count>53, positions = [1 8 16 17 4600 count count+1 count+16]; end
                for position = positions
                    damaged = codeword;
                    damaged(position) = ~damaged(position);
                    testCase.verifyFalse(sdr.ofdm.checkCRC16(damaged));
                end
            end
            testCase.verifyFalse(sdr.ofdm.checkCRC16(false(15,1)));
            testCase.verifyFalse(sdr.ofdm.checkCRC16([true;false(15,1)]));
            testCase.verifyFalse(sdr.ofdm.checkCRC16([zeros(16,1);2]));
        end
    end
    methods (Static)
        function remainder = legacyCRC(bits)
            % Frozen pre-migration implementation, used only as a test oracle.
            state = uint16(0);
            for bit = logical(bits(:)).'
                feedback = xor(bitget(state,16)~=0,bit);
                state = bitshift(state,1);
                if feedback, state = bitxor(state,uint16(hex2dec('1021'))); end
            end
            remainder = false(16,1);
            for k = 1:16, remainder(k) = bitget(state,17-k)~=0; end
        end
    end
end
