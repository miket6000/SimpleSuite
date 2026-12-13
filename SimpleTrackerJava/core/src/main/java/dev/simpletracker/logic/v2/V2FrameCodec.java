package dev.simpletracker.logic.v2;

import dev.simpletracker.model.v2.V2Protocol;

import java.util.ArrayList;
import java.util.List;

/**
 * Streaming V2 frame decoder + encoder (spec §3).
 *
 * Frame: A5 5A | 02 | TYPE | SEQ u16le | LEN u16le | payload | CRC16 u16le
 * over VER..payload end. Bad CRC / LEN > 128 frames are dropped silently
 * (the device-side behaviour mirrored here); the decoder resyncs by
 * scanning forward for the sync pattern, so a partial/garbled frame never
 * blocks subsequent frames.
 */
public final class V2FrameCodec {

    /** One decoded frame. */
    public record Frame(int type, int seq, byte[] payload) {
        public static Frame of(int type, int seq, byte[] payload) {
            return new Frame(type, seq, payload.clone());
        }
    }

    public enum State { SYNC1, SYNC2, VER, TYPE, SEQ, LEN, PAYLOAD, CRC }

    private State state = State.SYNC1;
    private int type;
    private int seq;
    private int len;
    private int got;
    private final byte[] payload = new byte[V2Protocol.MAX_PAYLOAD];
    private int crc;
    private int crcLo;
    private int sub;
    private long drops;

    public long drops() { return drops; }

    /** Feed any number of bytes; returns frames completed by this call. */
    public List<Frame> feed(byte[] data, int offset, int count) {
        List<Frame> out = new ArrayList<>();
        for (int i = 0; i < count; i++) {
            Frame f = feedByte(data[offset + i]);
            if (f != null) out.add(f);
        }
        return out;
    }

    public List<Frame> feed(byte[] data) {
        return feed(data, 0, data.length);
    }

    /** Returns a completed frame, or null. */
    private Frame feedByte(byte b) {
        switch (state) {
            case SYNC1 -> { if (b == (byte) V2Protocol.SYNC1) state = State.SYNC2; }
            case SYNC2 -> state = (b == (byte) V2Protocol.SYNC2) ? State.VER : State.SYNC1;
            case VER -> {
                if (b == (byte) V2Protocol.VERSION) {
                    crc = 0xFFFF;
                    crcByte(b);
                    state = State.TYPE;
                    sub = 0;
                } else {
                    state = State.SYNC1;
                    return feedByte(b);  // this byte may itself be a sync start
                }
            }
            case TYPE -> {
                type = b & 0xFF;
                crcByte(b);
                state = State.SEQ;
                sub = 0;
            }
            case SEQ -> {
                if (sub == 0) seq = b & 0xFF;
                else seq |= (b & 0xFF) << 8;
                crcByte(b);
                if (++sub == 2) { state = State.LEN; sub = 0; }
            }
            case LEN -> {
                // mirror the firmware exactly: CRC covers BOTH len bytes
                if (sub == 0) len = b & 0xFF;
                else len |= (b & 0xFF) << 8;
                crcByte(b);
                if (++sub == 2) {
                    if (len > V2Protocol.MAX_PAYLOAD) {
                        drops++;
                        state = State.SYNC1;
                        return null;
                    }
                    got = 0;
                    sub = 0;   // RX_CRC reuses the sub-counter
                    state = (len == 0) ? State.CRC : State.PAYLOAD;
                }
            }
            case PAYLOAD -> {
                payload[got++] = b;
                crcByte(b);
                if (got == len) { state = State.CRC; sub = 0; }
            }
            case CRC -> {
                if (sub == 0) {
                    crcLo = b & 0xFF;
                    sub = 1;
                } else {
                    int want = (crcLo & 0xFF) | ((b & 0xFF) << 8);
                    state = State.SYNC1;
                    if (want == crc) {
                        byte[] pl = new byte[len];
                        System.arraycopy(payload, 0, pl, 0, len);
                        return new Frame(type, seq, pl);
                    }
                    drops++;
                }
            }
        }
        return null;
    }

    private void crcByte(byte b) {
        crc ^= (b & 0xFF) << 8;
        for (int shift = 0; shift < 2; shift++) {
            crc = ((crc << 4) & 0xFFFF) ^ V2Crc.tableNibble((crc >> 12) & 0x0F);
        }
    }

    /** Build one frame (spec §3). */
    public static byte[] encode(int type, int seq, byte[] payload) {
        int plen = payload == null ? 0 : payload.length;
        if (plen > V2Protocol.MAX_PAYLOAD) throw new IllegalArgumentException("payload too long");
        byte[] out = new byte[V2Protocol.HEADER_LEN + plen + V2Protocol.CRC_LEN];
        out[0] = (byte) V2Protocol.SYNC1;
        out[1] = (byte) V2Protocol.SYNC2;
        out[2] = (byte) V2Protocol.VERSION;
        out[3] = (byte) type;
        out[4] = (byte) (seq & 0xFF);
        out[5] = (byte) ((seq >> 8) & 0xFF);
        out[6] = (byte) (plen & 0xFF);
        out[7] = (byte) ((plen >> 8) & 0xFF);
        if (plen > 0) System.arraycopy(payload, 0, out, 8, plen);
        int c = V2Crc.compute(out, 2, 6 + plen);
        out[8 + plen] = (byte) (c & 0xFF);
        out[9 + plen] = (byte) ((c >> 8) & 0xFF);
        return out;
    }
}
