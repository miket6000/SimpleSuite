package dev.simpletracker.model.v2;

/** V2 protocol constants (docs/COMMUNICATION_SPEC_V2.md). */
public final class V2Protocol {
    public static final int SYNC1 = 0xA5;
    public static final int SYNC2 = 0x5A;
    public static final int VERSION = 0x02;
    public static final int MAX_PAYLOAD = 128;
    public static final int HEADER_LEN = 8;   // sync2 + ver + type + seq2 + len2
    public static final int CRC_LEN = 2;
    public static final int MAX_FRAME = HEADER_LEN + MAX_PAYLOAD + CRC_LEN;

    // frame types (§3.1)
    public static final int TYPE_CMD = 0x01;
    public static final int TYPE_RSP_OK = 0x02;
    public static final int TYPE_RSP_ERR = 0x03;
    public static final int TYPE_EVT = 0x04;
    public static final int TYPE_DBG = 0x05;

    // error codes (§3.2)
    public static final int ERR_BAD_LEN = 1;
    public static final int ERR_BAD_OPCODE = 2;
    public static final int ERR_BAD_ARG = 3;
    public static final int ERR_BUSY = 4;
    public static final int ERR_NOT_SUPPORTED = 5;
    public static final int ERR_RADIO_BUSY = 6;
    public static final int ERR_NO_SUB = 7;
    public static final int ERR_BLOCKED = 8;

    // opcodes (§4)
    public static final int OP_HELLO = 0x00;
    public static final int OP_INFO = 0x01;
    public static final int OP_RADIO_CONFIG = 0x03;
    public static final int OP_RADIO_READ = 0x04;
    public static final int OP_DISCOVER = 0x05;
    public static final int OP_DISCOVER_CANCEL = 0x06;
    public static final int OP_PAIR = 0x07;
    public static final int OP_SUBSCRIBE = 0x09;
    public static final int OP_UNSUBSCRIBE = 0x0A;
    public static final int OP_SUBS_READ = 0x0B;
    public static final int OP_SEND_AIR = 0x0C;
    public static final int OP_VOLTAGE_REQ = 0x0D;
    public static final int OP_SETTINGS_GET = 0x0E;
    public static final int OP_SETTINGS_SET = 0x0F;
    public static final int OP_SETTINGS_SAVE = 0x10;
    public static final int OP_SETTINGS_RELOAD = 0x11;
    public static final int OP_REBOOT = 0x12;
    public static final int OP_FACTORY = 0x13;
    public static final int OP_DEBUG_MODE = 0x14;

    // events (§6.1)
    public static final int EVT_DISCOVERED = 0x01;
    public static final int EVT_DISCOVERY_DONE = 0x02;
    public static final int EVT_PAIR_STATUS = 0x03;
    public static final int EVT_TELEMETRY = 0x04;
    public static final int EVT_VOLTAGE = 0x05;
    public static final int EVT_LORA_RX = 0x06;
    public static final int EVT_OFFLINE = 0x07;
    public static final int EVT_OVERFLOW = 0x08;
    public static final int EVT_LOCAL_FIX = 0x09;

    // caps bits (§4.1)
    public static final int CAP_EVENTS = 1 << 0;
    public static final int CAP_SUBSCRIBE = 1 << 1;
    public static final int CAP_SETTINGS_PERSIST = 1 << 2;
    public static final int CAP_LOCAL_FIX_STREAM = 1 << 3;

    /** PairStatus codes (§4.7). */
    public enum PairStatus { ACKED(0), TIMEOUT(1), REJECTED(2);
        public final int code;
        PairStatus(int code) { this.code = code; }
        public static PairStatus from(int code) {
            return switch (code) { case 0 -> ACKED; case 1 -> TIMEOUT; case 2 -> REJECTED;
                default -> throw new IllegalArgumentException("bad status " + code); };
        }
    }

    private V2Protocol() {}
}
