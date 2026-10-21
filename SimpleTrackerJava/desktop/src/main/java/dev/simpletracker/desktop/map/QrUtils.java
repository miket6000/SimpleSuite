package dev.simpletracker.desktop.map;

import com.google.zxing.BarcodeFormat;
import com.google.zxing.WriterException;
import com.google.zxing.client.j2se.MatrixToImageWriter;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.qrcode.QRCodeWriter;
import javafx.scene.image.Image;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;

/** Small ZXing wrapper: text -> JavaFX {@link Image} QR code. */
public final class QrUtils {

    private QrUtils() {
    }

    public static Image generate(String text, int size) {
        try {
            QRCodeWriter writer = new QRCodeWriter();
            BitMatrix matrix = writer.encode(text, BarcodeFormat.QR_CODE, size, size);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            MatrixToImageWriter.writeToStream(matrix, "PNG", out);
            return new Image(new ByteArrayInputStream(out.toByteArray()));
        } catch (WriterException e) {
            throw new IllegalArgumentException("QR generation failed: " + e.getMessage(), e);
        } catch (IOException e) {
            throw new UncheckedIOException("QR PNG encoding failed", e);
        }
    }
}