package dev.simpletracker.logic.v2;

import dev.simpletracker.logic.v2.V2FrameCodec.Frame;
import dev.simpletracker.model.v2.V2Protocol;

import java.io.ByteArrayOutputStream;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;

/**
 * V2 session over a byte transport (spec §5): SEQ allocation, one-in-flight
 * command futures keyed on SEQ, 5 000 ms response timeout, EVT dispatch
 * (device event counter — never matched against CMD SEQ), HELLO gating and
 * reconnect handling.
 *
 * <p>Threading: callbacks from the transport thread are marshalled through
 * the session executor; {@code send()} blocks the calling thread (existing
 * GroundStationService contract) for up to the 5 s response budget.
 */
public final class V2Session {

    /** Terminal response to a command. */
    public record Rsp(int seq, boolean ok, int errorCode, byte[] payload) {
        public static Rsp ok(int seq, byte[] payload) { return new Rsp(seq, true, 0, payload); }
        public static Rsp err(int seq, int code) { return new Rsp(seq, false, code, new byte[0]); }
    }

    /** Connection states (§5.4). */
    public enum State { DISCONNECTED, CONNECTING, OPERATIONAL }

    /** Async device events (§6.1). Delivered on the session executor. */
    public interface EventListener {
        void onEvent(int eventSeq, int eventId, byte[] payload);
    }

    /** DBG frames (§4.17) — optional, never relied upon. */
    public interface DebugListener {
        void onDebug(String line);
    }

    private static final long RESPONSE_BUDGET_MS = 5_000;

    public interface Transport {
        void send(byte[] data);
        void onDataReceived(Consumer<byte[]> listener);
    }

    private final Transport transport;
    private final ScheduledExecutorService executor =
            Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "v2-session");
                t.setDaemon(true);
                return t;
            });
    private final AtomicInteger seqCounter = new AtomicInteger(0);
    private final Map<Integer, PendingCmd> pending = new ConcurrentHashMap<>();
    private final ByteArrayOutputStream rxBuffer = new ByteArrayOutputStream();
    private final V2FrameCodec codec = new V2FrameCodec();

    private volatile State state = State.DISCONNECTED;
    private volatile String helloUid;
    private volatile Consumer<State> stateListener = s -> {};
    private volatile EventListener eventListener = (s, e, p) -> {};
    private volatile DebugListener debugListener = l -> {};
    private volatile Runnable malformedListener = () -> {};

    private static final class PendingCmd {
        final long createdMs;
        final Consumer<Rsp> completer;
        ScheduledFuture<?> timeout;

        PendingCmd(long createdMs, Consumer<Rsp> completer) {
            this.createdMs = createdMs;
            this.completer = completer;
        }
    }

    public V2Session(Transport transport) {
        this.transport = transport;
        transport.onDataReceived(this::onBytes);
    }

    public State state() { return state; }

    public void onState(Consumer<State> listener) { stateListener = listener; }
    public void onEvent(EventListener listener) { eventListener = listener; }
    public void onDebug(DebugListener listener) { debugListener = listener; }
    public void onMalformed(Runnable listener) { malformedListener = listener; }

    private void setState(State s) {
        state = s;
        stateListener.accept(s);
    }

    private void onBytes(byte[] data) {
        executor.execute(() -> {
            rxBuffer.write(data, 0, data.length);
            byte[] all = rxBuffer.toByteArray();
            long dropsBefore = codec.drops();
            List<Frame> frames = codec.feed(all, 0, all.length);
            rxBuffer.reset();
            // fire on the delta only — the counter is cumulative, so a
            // >0 check would spam every future batch after the first drop
            if (codec.drops() > dropsBefore) {
                malformedListener.run();
            }
            for (Frame f : frames) {
                handle(f);
            }
        });
    }

    private void handle(Frame f) {
        switch (f.type()) {
            case V2Protocol.TYPE_RSP_OK -> complete(f.seq(), Rsp.ok(f.seq(), f.payload()));
            case V2Protocol.TYPE_RSP_ERR -> {
                int code = f.payload().length > 0 ? (f.payload()[0] & 0xFF) : 0;
                complete(f.seq(), Rsp.err(f.seq(), code));
            }
            case V2Protocol.TYPE_EVT -> {
                if (f.payload().length > 0) {
                    eventListener.onEvent(f.seq(), f.payload()[0] & 0xFF,
                            tail(f.payload()));
                }
            }
            case V2Protocol.TYPE_DBG -> debugListener.onDebug(
                    new String(f.payload(), java.nio.charset.StandardCharsets.UTF_8));
            default -> { /* spec: device never receives other types */ }
        }
    }

    private static byte[] tail(byte[] payload) {
        byte[] out = new byte[payload.length - 1];
        System.arraycopy(payload, 1, out, 0, out.length);
        return out;
    }

    private void complete(int seq, Rsp rsp) {
        PendingCmd p = pending.remove(seq);
        if (p == null) return;
        if (p.timeout != null) p.timeout.cancel(false);
        p.completer.accept(rsp);
    }

    /**
     * Queue one command; blocks the caller until the terminal response or
     * the 5 s budget expires. Returns null on timeout / session down.
     *
     * <p>Contract: <b>never call this (or any other blocking
     * {@code GroundStationService} op) from the session executor</b> —
     * from an {@code EventListener}/{@code DebugListener} callback, or any
     * code running on the transport/session threads. The response is
     * delivered by that same single-thread executor; a synchronous call
     * from it deadlocks until the 5 s budget expires. Block only from the
     * application's own state/UI threads (TrackerProvider re-marshals
     * events onto its own executor for exactly this reason).
     */
    public Rsp send(int opcode, byte[] payload) {
        if (state == State.DISCONNECTED) return null;
        int seq = seqCounter.incrementAndGet() & 0xFFFF;
        // CMD payload = [opcode u8][args...] (spec §4)
        byte[] body = new byte[1 + (payload == null ? 0 : payload.length)];
        body[0] = (byte) opcode;
        if (payload != null && payload.length > 0) {
            System.arraycopy(payload, 0, body, 1, payload.length);
        }
        byte[] frame = V2FrameCodec.encode(V2Protocol.TYPE_CMD, seq, body);
        Object waiter = new Object();
        long deadline = System.currentTimeMillis() + RESPONSE_BUDGET_MS;
        final PendingCmd[] pendingRef = new PendingCmd[1];
        final Rsp[] result = new Rsp[1];
        PendingCmd p = new PendingCmd(System.currentTimeMillis(), rsp -> {
            synchronized (waiter) {
                result[0] = rsp;
                waiter.notifyAll();
            }
        });
        pending.put(seq, p);
        pendingRef[0] = p;
        try {
            transport.send(frame);
        } catch (RuntimeException e) {
            pending.remove(seq);
            return null;
        }
        synchronized (waiter) {
            while (result[0] == null
                    && System.currentTimeMillis() < deadline) {
                try {
                    waiter.wait(deadline - System.currentTimeMillis());
                } catch (InterruptedException e) {
                    break;
                }
            }
        }
        PendingCmd leftover = pending.remove(seq);
        if (leftover != null && leftover.timeout != null) leftover.timeout.cancel(false);
        return result[0];
    }

    /** HELLO (§4.1). Returns the caps word, or -1 on failure. The uid is
     *  captured from the HELLO payload ([fw2][caps u16][uid u32]). */
    public int hello() {
        setState(State.CONNECTING);
        Rsp rsp = send(V2Protocol.OP_HELLO, new byte[0]);
        if (rsp == null || !rsp.ok() || rsp.payload().length < 8) {
            setState(State.DISCONNECTED);
            return -1;
        }
        int caps = (rsp.payload()[2] & 0xFF) | ((rsp.payload()[3] & 0xFF) << 8);
        helloUid = String.format("%08x",
                (rsp.payload()[4] & 0xFFL) | ((rsp.payload()[5] & 0xFFL) << 8)
                | ((rsp.payload()[6] & 0xFFL) << 16) | ((rsp.payload()[7] & 0xFFL) << 24));
        setState(State.OPERATIONAL);
        return caps;
    }

    /** Ground-station UID from the last HELLO, or null. */
    public String lastHelloUid() { return helloUid; }

    public void markDisconnected() {
        if (state != State.DISCONNECTED) {
            setState(State.DISCONNECTED);
            helloUid = null;
            // fail any pending commands so their threads unblock
            for (Integer seq : pending.keySet()) {
                complete(seq, Rsp.err(seq, V2Protocol.ERR_NOT_SUPPORTED));
            }
            pending.clear();
        }
    }

    /** True while OPERATIONAL. Every downstream op asserts this first. */
    public boolean isOperational() { return state == State.OPERATIONAL; }

    public long evtSeq() { return 0; /* device counter lives in EVT frames */ }

    public void dispose() {
        executor.shutdownNow();
    }
}
