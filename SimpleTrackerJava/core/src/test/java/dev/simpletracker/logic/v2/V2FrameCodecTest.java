package dev.simpletracker.logic.v2;

import dev.simpletracker.model.v2.V2Protocol;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** Wire vectors from spec Appendix A (cross-checked with the firmware's
 *  tools/v2bench.py reference codec). */
class V2FrameCodecTest {

    private static byte[] hex(String s) {
        String clean = s.replaceAll("[^0-9A-Fa-f]", "");
        byte[] out = new byte[clean.length() / 2];
        for (int i = 0; i < out.length; i++)
            out[i] = (byte) Integer.parseInt(clean.substring(i * 2, i * 2 + 2), 16);
        return out;
    }

    @Test
    void appendixA_vectors_decodeByteExact() {
        // 1) HELLO cmd SEQ=1
        byte[] hello = hex("A5 5A 02 01 01 00 01 00 00 EC 49");
        byte[] encoded = V2FrameCodec.encode(V2Protocol.TYPE_CMD, 1, new byte[]{0x00});
        assertArrayEquals(hello, encoded);
        // 3) INFO cmd SEQ=2
        assertArrayEquals(hex("A5 5A 02 01 02 00 01 00 01 1F B7"),
                V2FrameCodec.encode(V2Protocol.TYPE_CMD, 2, new byte[]{0x01}));
        // 4) DISCOVER cmd SEQ=3 window=6000 max=10
        assertArrayEquals(hex("A5 5A 02 01 03 00 04 00 05 70 17 0A A7 45"),
                V2FrameCodec.encode(V2Protocol.TYPE_CMD, 3,
                        hex("05 70 17 0A")));
        // 5) SUBSCRIBE cmd SEQ=4 uid a1b2c3d4 flags=AUTO_PAIR
        assertArrayEquals(hex("A5 5A 02 01 04 00 06 00 09 D4 C3 B2 A1 01 2B 07"),
                V2FrameCodec.encode(V2Protocol.TYPE_CMD, 4,
                        hex("09 D4 C3 B2 A1 01")));
        // 6) EVT_DISCOVERED event SEQ=4
        assertArrayEquals(hex("A5 5A 02 04 04 00 06 00 01 D4 C3 B2 A1 B8 95 B5"),
                V2FrameCodec.encode(V2Protocol.TYPE_EVT, 4,
                        hex("01 D4 C3 B2 A1 B8")));
        // 7) EVT_TELEMETRY event SEQ=5, zero packet (payload = ev 1 + uid 4
        //    + rssi 1 + 19 B packet = 25; frame = 8 + 25 + 2 = 35)
        byte[] payload7 = new byte[25];
        payload7[0] = 0x04;
        System.arraycopy(hex("D4 C3 B2 A1"), 0, payload7, 1, 4);
        payload7[5] = (byte) 0xB8;
        byte[] expected7 = new byte[35];
        expected7[0] = (byte) 0xA5; expected7[1] = (byte) 0x5A;
        expected7[2] = 0x02; expected7[3] = 0x04;
        expected7[4] = 0x05; expected7[5] = 0x00;
        expected7[6] = 0x19; expected7[7] = 0x00;
        System.arraycopy(payload7, 0, expected7, 8, 25);
        int crc7 = V2Crc.compute(expected7, 2, 31);
        expected7[33] = (byte) (crc7 & 0xFF);
        expected7[34] = (byte) ((crc7 >> 8) & 0xFF);
        assertArrayEquals(expected7, V2FrameCodec.encode(V2Protocol.TYPE_EVT, 5, payload7));

        // 8) RSP_ERR SEQ=9 BAD_ARG
        assertArrayEquals(hex("A5 5A 02 03 09 00 01 00 03 E2 F0"),
                V2FrameCodec.encode(V2Protocol.TYPE_RSP_ERR, 9, new byte[]{0x03}));
    }

    @Test
    void decode_roundTripsAllVectorTypes() {
        byte[] blob = hex("A5 5A 02 01 01 00 01 00 00 EC 49"
                + " A5 5A 02 02 01 00 08 00 02 00 0F 00 4D 3C 2B 1A 4C 58"
                + " A5 5A 02 04 04 00 06 00 01 D4 C3 B2 A1 B8 95 B5"
                + " A5 5A 02 03 09 00 01 00 03 E2 F0");
        V2FrameCodec dec = new V2FrameCodec();
        List<V2FrameCodec.Frame> frames = dec.feed(blob);
        assertEquals(4, frames.size());
        assertEquals(V2Protocol.TYPE_CMD, frames.get(0).type());
        assertEquals(1, frames.get(0).seq());
        assertEquals(V2Protocol.TYPE_RSP_OK, frames.get(1).type());
        assertEquals(8, frames.get(1).payload().length);
        assertEquals(V2Protocol.TYPE_EVT, frames.get(2).type());
        assertEquals(6, frames.get(2).payload().length);
        assertEquals(V2Protocol.TYPE_RSP_ERR, frames.get(3).type());
        assertEquals(1, frames.get(3).payload().length);
        assertEquals(0, dec.drops());
    }

    @Test
    void decode_toleratesSplitFeeds() {
        byte[] blob = hex("A5 5A 02 01 01 00 01 00 00 EC 49");
        V2FrameCodec dec = new V2FrameCodec();
        int seen = 0;
        for (byte b : blob) seen += dec.feed(new byte[]{b}).size();
        assertEquals(1, seen);
    }

    @Test
    void decode_dropsCorruptCrcAndResyncs() {
        byte[] good = hex("A5 5A 02 01 01 00 01 00 00 EC 49");
        byte[] corrupt = V2FrameCodec.encode(V2Protocol.TYPE_CMD, 2, new byte[]{0x00});
        corrupt[corrupt.length - 1] ^= 0x01;  // mangle the CRC high byte
        V2FrameCodec dec = new V2FrameCodec();
        List<V2FrameCodec.Frame> frames = dec.feed(good);
        frames.addAll(dec.feed(corrupt));
        frames.addAll(dec.feed(good));
        assertEquals(2, frames.size());
        assertEquals(1, dec.drops());
    }

    @Test
    void decode_dropsOversizedLen() {
        byte[] bad = hex("A5 5A 02 01 01 00 81 00 00 00 00");
        V2FrameCodec dec = new V2FrameCodec();
        assertEquals(0, dec.feed(bad).size());
        assertEquals(1, dec.drops());
        // and the next good frame still lands
        assertEquals(1, dec.feed(hex("A5 5A 02 01 01 00 01 00 00 EC 49")).size());
    }

    @Test
    void encode_rejectsOversizedPayload() {
        assertThrows(IllegalArgumentException.class,
                () -> V2FrameCodec.encode(V2Protocol.TYPE_CMD, 1, new byte[129]));
    }
}
