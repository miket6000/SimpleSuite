package dev.simpletracker.state;

import dev.simpletracker.logic.v2.V2FrameCodec;
import dev.simpletracker.model.v2.V2Protocol;
import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.function.Consumer;

/**
 * Scripted V2 device for provider tests: answers command frames with canned
 * responses and queues async EVT_* frames (PAIR_STATUS, TELEMETRY, ...)
 * that the session must marshal. Unlike the v1 fake, replies are NOT
 * synchronous inside send() — events interleave after the response,
 * matching real device behaviour.
 */
public final class FakeV2Device implements SerialTransport {

    /** One scripted command match → response payload (+ optional events). */
    public static final class Scripted {
        final int opcode;
        final byte[] response;
        final List<byte[]> events;

        public Scripted(int opcode, byte[] response, List<byte[]> events) {
            this.opcode = opcode;
            this.response = response;
            this.events = events;
        }
    }

    private final List<Scripted> scripts = new ArrayList<>();
    /** Every CMD frame the host sent (opcode byte at [8], args from [9]). */
    public final List<byte[]> sentFrames = new ArrayList<>();
    private final BlockingQueue<byte[]> rx = new LinkedBlockingQueue<>();
    private volatile Consumer<byte[]> listener;
    private boolean open;
    private String uid = "00000000";
    private byte[] helloPayload;

    /** Queue a raw device→host frame; delivered on the next pump(). */
    public void queueFrame(int type, int seq, byte[] payload) {
        byte[] frame = V2FrameCodec.encode(type, seq, payload);
        for (byte b : frame) rx.add(new byte[]{b});
    }

    /** Script a command: when a CMD with this opcode arrives, reply RSP_OK. */
    public void onCommand(int opcode) {
        scripts.add(new Scripted(opcode, new byte[0], List.of()));
    }

    /** Script a command with a response payload (+ async EVT payloads queued
     *  after the RSP frame). */
    public void onCommand(int opcode, byte[] response, List<byte[]> events) {
        scripts.add(new Scripted(opcode, response, events));
    }

    /** Deliver everything queued so far to the host listener (one batch). */
    public void pump() {
        List<byte[]> batch = new ArrayList<>();
        rx.drainTo(batch);
        byte[] all = new byte[batch.size()];
        for (int i = 0; i < batch.size(); i++) all[i] = batch.get(i)[0];
        Consumer<byte[]> cb = listener;
        if (cb != null && all.length > 0) cb.accept(all);
    }

    /** The UID the fake HELLO answers with (8 hex chars). */
    public void setUid(String uid) {
        this.uid = uid;
        byte[] uidB = new byte[4];
        for (int i = 0; i < 4; i++) {
            uidB[3 - i] = (byte) Integer.parseInt(uid.substring(i * 2, i * 2 + 2), 16);
        }
        // HELLO payload: [fw_major][fw_minor][caps u16][uid u32] (caps 0x000B)
        helloPayload = new byte[]{0x02, 0x00, 0x0B, 0x00,
                uidB[0], uidB[1], uidB[2], uidB[3]};
    }

    // ---- SerialTransport (byte-raw) -------------------------------------------

    @Override
    public void send(byte[] data) {
        if (data.length < 10) return;
        boolean autoDeliver = listener != null;
        int opcode = data[8] & 0xFF;
        sentFrames.add(data.clone());
        byte[] response = new byte[0];
        List<byte[]> events = List.of();
        for (Scripted s : scripts) {
            if (s.opcode == opcode) {
                response = s.response;
                events = s.events;
                break;
            }
        }
        if (opcode == 0x00) {
            response = helloPayload;   // scripted HELLO
        }
        // Deliver synchronously (real serial answers in ms, well inside the
        // 5 s budget). Later-queued manual frames still wait for pump().
        if (autoDeliver) {
            byte[] rsp = V2FrameCodec.encode(0x02, seqOf(data), response);
            listener.accept(rsp);
            for (byte[] ev : events) {
                listener.accept(V2FrameCodec.encode(0x04, 1, ev));
            }
        } else {
            byte[] rsp = V2FrameCodec.encode(0x02, seqOf(data), response);
            for (byte b : rsp) rx.add(new byte[]{b});
            for (byte[] ev : events) {
                byte[] f = V2FrameCodec.encode(0x04, 1, ev);
                for (byte b : f) rx.add(new byte[]{b});
            }
        }
    }

    private static int seqOf(byte[] frame) {
        return (frame[4] & 0xFF) | ((frame[5] & 0xFF) << 8);
    }

    @Override
    public void onDataReceived(Consumer<byte[]> l) { this.listener = l; }

    @Override public void onError(Consumer<Object> l) {}
    @Override public void onDone(Runnable l) {}

    // ---- lifecycle ------------------------------------------------------------

    @Override public List<String> listPorts() { return List.of("/dev/fake0"); }
    @Override public SerialDeviceInfo getDeviceInfo(String portName) {
        return new SerialDeviceInfo("/dev/fake0", "Fake", null, 0xcafe, 0x4000, null);
    }
    @Override public List<SerialDeviceInfo> getSimpleTrackerDevices() {
        return List.of(getDeviceInfo("/dev/fake0"));
    }
    @Override public boolean isOpen() { return open; }
    @Override public void flushInputBuffer() { rx.clear(); }
    @Override public boolean openPort(String portName, int baudRate) {
        open = true;
        return true;
    }
    @Override public void closePort() { open = false; }
    @Override public void dispose() { open = false; }
}
