package org.example.mixiang;

import com.google.zxing.BinaryBitmap;
import com.google.zxing.DecodeHintType;
import com.google.zxing.LuminanceSource;
import com.google.zxing.ReaderException;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.util.Collections;

/** Local, QR-only decoding. Never interpret the result as a URL or launch an intent. */
final class QRDecoder {
    static String read(LuminanceSource source) {
        for (int i = 0; i < 2; i++) {
            try {
                BinaryBitmap image = new BinaryBitmap(new HybridBinarizer(i == 0 ? source : source.invert()));
                return new QRCodeReader().decode(image,
                        Collections.singletonMap(DecodeHintType.TRY_HARDER, Boolean.TRUE)).getText();
            } catch (ReaderException ignored) {
                // The camera will present another frame.
            }
        }
        return null;
    }
}
