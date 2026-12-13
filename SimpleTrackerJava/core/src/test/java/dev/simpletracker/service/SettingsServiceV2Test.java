package dev.simpletracker.service;

import dev.simpletracker.state.FakeV2Device;
import dev.simpletracker.model.v2.V2Protocol;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** §4.13/§4.14 settings load + upload against the scripted device. */
class SettingsServiceV2Test {

    private static byte[] table(Object... kv) {
        // [n]['label'][value u32 LE] rows
        byte[] out = new byte[1 + kv.length / 2 * 5];
        out[0] = (byte) (kv.length / 2);
        int o = 1;
        for (int i = 0; i < kv.length; i += 2) {
            Object k = kv[i];
            out[o] = (byte) (k instanceof Character ? (char) k : (int) k);
            int v = (Integer) kv[i + 1];
            out[o + 1] = (byte) v; out[o + 2] = (byte) (v >> 8);
            out[o + 3] = (byte) (v >> 16); out[o + 4] = (byte) (v >> 24);
            o += 5;
        }
        return out;
    }

    /** HELLO-gated connect: the session refuses commands before HELLO. */
    private record Rig(FakeV2Device fake, GroundStationService gs, LoggingService log) {}

    private Rig rig() {
        FakeV2Device fake = new FakeV2Device();
        fake.setUid("d0f85e68");
        fake.onCommand(V2Protocol.OP_INFO, new byte[16], List.of());
        fake.onCommand(V2Protocol.OP_SUBS_READ, new byte[]{0}, List.of());
        LoggingService log = new LoggingService();
        GroundStationService gs = new GroundStationService(fake, log);
        assertNotNull(gs.connect("/dev/fake0"));
        return new Rig(fake, gs, log);
    }

    @Test
    void loadMapsDeviceTableIntoSettings() {
        Rig r = rig();
        r.fake().onCommand(V2Protocol.OP_SETTINGS_GET,
                table('b', 3, 's', 10), List.of());
        SettingsService svc = new SettingsService(r.gs(), r.log());
        svc.loadFromDevice();
        assertEquals(3, svc.settings().get("b").value());
        assertEquals(10, svc.settings().get("s").value());
        // untouched defaults stay
        assertEquals(1, svc.settings().get("c").value());
    }

    @Test
    void loadEmptyTableKeepsDefaults() {
        Rig r = rig();
        r.fake().onCommand(V2Protocol.OP_SETTINGS_GET, new byte[]{0}, List.of());
        SettingsService svc = new SettingsService(r.gs(), r.log());
        svc.loadFromDevice();
        // defaults preserved
        assertEquals(4, svc.settings().get("b").value());
    }

    @Test
    void uploadSendsSettingsSetOnlyForModified() {
        Rig r = rig();
        r.fake().onCommand(V2Protocol.OP_SETTINGS_GET, table('b', 3), List.of());
        r.fake().onCommand(V2Protocol.OP_SETTINGS_SET, new byte[0], List.of());
        SettingsService svc = new SettingsService(r.gs(), r.log());
        svc.loadFromDevice();
        // modify two settings → both uploaded
        svc.settings().get("b").setValue(4);
        svc.settings().get("s").setValue(7);
        assertTrue(svc.uploadToDevice());
        long setCmds = r.fake().sentFrames.stream()
                .filter(f -> (f[8] & 0xFF) == V2Protocol.OP_SETTINGS_SET).count();
        assertEquals(2, setCmds);
        // args: [label][value u32 LE] after the opcode byte — select 'b' by label
        byte[] first = r.fake().sentFrames.stream()
                .filter(f -> (f[8] & 0xFF) == V2Protocol.OP_SETTINGS_SET
                        && (f[9] & 0xFF) == 'b').findFirst().orElseThrow();
        assertEquals('b', first[9] & 0xFF);
        assertEquals(4, (first[10] & 0xFF) | ((first[11] & 0xFF) << 8)
                | ((first[12] & 0xFF) << 16) | ((first[13] & 0xFF) << 24));
    }
}
