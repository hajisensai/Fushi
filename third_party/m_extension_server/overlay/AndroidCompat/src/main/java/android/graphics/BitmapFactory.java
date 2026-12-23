package android.graphics;

import java.awt.AlphaComposite;
import java.awt.Graphics2D;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.Iterator;
import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.stream.ImageInputStream;

public class BitmapFactory {
    public static class Options {
        /** Every bitmap here is mutable; the field exists because extensions set it. */
        public boolean inMutable;

        /** A hint on Android too: the decoded bitmap may use another config. */
        public Bitmap.Config inPreferredConfig = Bitmap.Config.ARGB_8888;
    }

    /** Returns null, as Android does, when the data is not an image in a known format. */
    public static Bitmap decodeStream(InputStream inputStream) {
        if (inputStream == null) {
            return null;
        }
        try (ImageInputStream input = ImageIO.createImageInputStream(inputStream)) {
            Iterator<ImageReader> readers = ImageIO.getImageReaders(input);
            if (!readers.hasNext()) {
                return null;
            }
            ImageReader reader = readers.next();
            try {
                reader.setInput(input);
                return new Bitmap(toDrawable(reader.read(0, reader.getDefaultReadParam())));
            } finally {
                reader.dispose();
            }
        } catch (IOException ex) {
            throw new RuntimeException(ex);
        }
    }

    public static Bitmap decodeStream(InputStream inputStream, Rect outPadding, Options opts) {
        return decodeStream(inputStream);
    }

    public static Bitmap decodeByteArray(byte[] data, int offset, int length) {
        if ((offset | length) < 0 || data.length < offset + length) {
            throw new ArrayIndexOutOfBoundsException();
        }
        return decodeStream(new ByteArrayInputStream(data, offset, length));
    }

    public static Bitmap decodeByteArray(byte[] data, int offset, int length, Options opts) {
        return decodeByteArray(data, offset, length);
    }

    /**
     * Android decodes to true colour. ImageIO keeps the file's own layout, and a palette or
     * greyscale image can then hold no other colours: whatever an extension draws on it or
     * copies out of it comes out wrong. True colour layouts are used as they are.
     */
    private static BufferedImage toDrawable(BufferedImage image) {
        switch (image.getType()) {
            case BufferedImage.TYPE_INT_ARGB:
            case BufferedImage.TYPE_INT_RGB:
            case BufferedImage.TYPE_3BYTE_BGR:
            case BufferedImage.TYPE_4BYTE_ABGR:
                return image;
            default:
                BufferedImage result =
                        new BufferedImage(image.getWidth(), image.getHeight(), BufferedImage.TYPE_INT_ARGB);
                Graphics2D graphics = result.createGraphics();
                graphics.setComposite(AlphaComposite.Src);
                graphics.drawImage(image, 0, 0, null);
                graphics.dispose();
                return result;
        }
    }
}
