package dev.simpletracker.logic.v2;

import dev.simpletracker.logic.v2.V2Session.Rsp;
import dev.simpletracker.model.v2.V2Protocol;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.function.Consumer;
import java.util.concurrent.atomic.AtomicReference;

import static org.junit.jupiter.api.Assertions.*;

/** §5 session semantics against a scripted transport. */
class V2SessionTest {

    /** In-memory transport feeding canned bytes after each send. */
    static final class FakeTransport implements V2Session.Transport {
        final List<byte[]> sent = new java.util.ArrayList<>();
        byte[] nextBytes;

        @Override public void send(byte[] data) {
            sent.add(data);
            byte[] feed = nextBytes;
            nextBytes = null;
            if (feed != null && dataListener != null) {
                dataListener.accept(feed);
            }
        }

        volatile Consumer<byte[]> dataListener;

        @Override public void onDataReceived(Consumer<byte[]> l) { this.dataListener = l; }
    }

    @Test
    void helloParsesCapsAndUid() {
        FakeTransport t = new FakeTransport();
        V2Session s = new V2Session(t);
        // HELLO rsp: fw 2.0 caps 0x000B uid d0f85e68
        t.nextBytes = V2FrameCodec.encode(V2Protocol.TYPE_RSP_OK, 1,
                new byte[]{0x02, 0x00, 0x0B, 0x00, (byte) 0x68, (byte) 0x5E,
                           (byte) 0xF8, (byte) 0xD0});
        int caps = s.hello();
        assertEquals(0x000B, caps);
        assertEquals("d0f85e68", s.lastHelloUid());
        assertTrue(s.isOperational());
    }

    @Test
    void commandTimesOutWhenDeviceIsSilent() {
        FakeTransport t = new FakeTransport();
        V2Session s = new V2Session(t);
        t.nextBytes = V2FrameCodec.encode(V2Protocol.TYPE_RSP_OK, 1,
                new byte[]{0x02, 0x00, 0x0B, 0x00, (byte) 0x68, (byte) 0x5E,
                           (byte) 0xF8, (byte) 0xD0});
        s.hello();
        long t0 = System.currentTimeMillis();
        Rsp rsp = s.send(V2Protocol.OP_RADIO_READ, null);
        long dt = System.currentTimeMillis() - t0;
        assertNull(rsp);
        assertTrue(dt >= 4900 && dt < 6500, "budget ~5 s, was " + dt + " ms");
        assertTrue(t.sent.size() >= 2);
    }

    @Test
    void rspErrMapsToErrorCode() {
        FakeTransport t = new FakeTransport();
        V2Session s = new V2Session(t);
        t.nextBytes = V2FrameCodec.encode(V2Protocol.TYPE_RSP_OK, 1,
                new byte[]{0x02, 0x00, 0x0B, 0x00, (byte) 0x68, (byte) 0x5E,
                           (byte) 0xF8, (byte) 0xD0});
        s.hello();
        // RADIO_CONFIG with sf=4 → RSP_ERR BAD_ARG(3)
        byte[] frame = V2FrameCodec.encode(V2Protocol.TYPE_RSP_ERR, 2, new byte[]{3});
        t.nextBytes = frame;
        Rsp rsp = s.send(V2Protocol.OP_RADIO_CONFIG, new byte[9]);
        assertNotNull(rsp);
        assertFalse(rsp.ok());
        assertEquals(V2Protocol.ERR_BAD_ARG, rsp.errorCode());
    }

    @Test
    void eventsDispatchWithTheirOwnCounter() {
        FakeTransport t = new FakeTransport();
        V2Session s = new V2Session(t);
        AtomicReference<int[]> evt = new AtomicReference<>();
        s.onEvent((seq, id, payload) -> evt.set(new int[]{seq, id}));
        t.nextBytes = V2FrameCodec.encode(V2Protocol.TYPE_RSP_OK, 1,
                new byte[]{0x02, 0x00, 0x0B, 0x00, (byte) 0x68, (byte) 0x5E,
                           (byte) 0xF8, (byte) 0xD0});
        s.hello();
        // EVT_DISCOVERED with device event SEQ=42 (≠ CMD SEQ)
        byte[] evtFrame = V2FrameCodec.encode(V2Protocol.TYPE_EVT, 42,
                new byte[]{0x01, (byte) 0xD4, (byte) 0xC3, (byte) 0xB2, (byte) 0xA1, (byte) 0xB8});
        t.nextBytes = evtFrame;
        // trigger a send to pump the framing (any op; response missing → null)
        s.send(V2Protocol.OP_RADIO_READ, null);
        assertNotNull(evt.get());
        assertEquals(42, evt.get()[0]);
        assertEquals(V2Protocol.EVT_DISCOVERED, evt.get()[1]);
    }

    private static byte[] hex(String s) {
        String clean = s.replaceAll("[^0-9A-Fa-f]", "");
        byte[] out = new byte[clean.length() / 2];
        for (int i = 0; i < out.length; i++)
            out[i] = (byte) Integer.parseInt(clean.substring(i * 2, i * 2 + 2), 16);
        return out;
    }
}
