package android.graphics;

import android.annotation.ColorInt;
import android.annotation.ColorLong;
import android.annotation.NonNull;
import android.graphics.Path;
import android.graphics.RectF;
import java.awt.AlphaComposite;
import java.awt.BasicStroke;
import java.awt.Composite;
import java.awt.Graphics2D;
import java.awt.Rectangle;
import java.awt.RenderingHints;
import java.awt.Shape;
import java.awt.font.TextAttribute;
import java.awt.font.GlyphVector;
import java.awt.geom.AffineTransform;
import java.awt.geom.Rectangle2D;
import java.awt.image.BufferedImage;
import java.text.AttributedString;
import java.util.ArrayList;
import java.util.List;

public final class Canvas {
    private BufferedImage canvasImage;
    private Graphics2D canvas;
    private final List<SavedState> savedStates = new ArrayList<>();

    private static final String TAG = "Canvas";

    public Canvas(Bitmap bitmap) {
        canvasImage = bitmap.getImage();
        canvas = canvasImage.createGraphics();
    }

    public void drawBitmap(Bitmap sourceBitmap, Rect src, Rect dst, Paint paint) {
        drawImage(sourceBitmap.getImage(), src, dst.left, dst.top, dst.right, dst.bottom, paint);
    }

    public void drawBitmap(Bitmap sourceBitmap, Rect src, RectF dst, Paint paint) {
        drawImage(sourceBitmap.getImage(), src, dst.left, dst.top, dst.right, dst.bottom, paint);
    }

    public void drawBitmap(Bitmap sourceBitmap, Matrix matrix, Paint paint) {
        drawImage(sourceBitmap.getImage(), matrix.toAffineTransform(), paint);
    }

    public void drawBitmap(Bitmap sourceBitmap, float left, float top, Paint paint) {
        drawImage(sourceBitmap.getImage(), AffineTransform.getTranslateInstance(left, top), paint);
    }

    /**
     * Draws the {@code src} part of an image (null: all of it) stretched over the destination. As on
     * Android, a {@code src} that reaches past the image draws only the part that exists.
     */
    private void drawImage(BufferedImage image, Rect src, float left, float top, float right, float bottom,
            Paint paint) {
        Rect wanted = src != null ? src : new Rect(0, 0, image.getWidth(), image.getHeight());
        if (wanted.isEmpty() || left >= right || top >= bottom) return;
        Rectangle part = new Rectangle(wanted.left, wanted.top, wanted.width(), wanted.height())
                .intersection(new Rectangle(image.getWidth(), image.getHeight()));
        if (part.isEmpty()) return;

        double scaleX = (double) (right - left) / wanted.width();
        double scaleY = (double) (bottom - top) / wanted.height();
        AffineTransform placement = AffineTransform.getTranslateInstance(
                left + (part.x - wanted.left) * scaleX, top + (part.y - wanted.top) * scaleY);
        placement.scale(scaleX, scaleY);
        drawImage(image.getSubimage(part.x, part.y, part.width, part.height), placement, paint);
    }

    private void drawImage(BufferedImage image, AffineTransform placement, Paint paint) {
        if (paint == null) {
            canvas.setRenderingHint(RenderingHints.KEY_INTERPOLATION,
                    RenderingHints.VALUE_INTERPOLATION_NEAREST_NEIGHBOR);
            canvas.drawImage(image, placement, null);
            return;
        }
        canvas.setRenderingHint(RenderingHints.KEY_INTERPOLATION, paint.isFilterBitmap()
                ? RenderingHints.VALUE_INTERPOLATION_BILINEAR
                : RenderingHints.VALUE_INTERPOLATION_NEAREST_NEIGHBOR);
        Composite composite = canvas.getComposite();
        canvas.setComposite(AlphaComposite.getInstance(AlphaComposite.SRC_OVER, Color.alpha(paint.getColorLong())));
        canvas.drawImage(filtered(image, paint.getColorFilter()), placement, null);
        canvas.setComposite(composite);
    }

    private static BufferedImage filtered(BufferedImage image, ColorFilter filter) {
        if (filter == null) return image;
        int width = image.getWidth();
        int height = image.getHeight();
        int[] pixels = image.getRGB(0, 0, width, height, null, 0, width);
        for (int i = 0; i < pixels.length; i++) {
            pixels[i] = filter.filter(pixels[i]);
        }
        BufferedImage result = new BufferedImage(width, height, BufferedImage.TYPE_INT_ARGB);
        result.setRGB(0, 0, width, height, pixels, 0, width);
        return result;
    }

    public int getWidth() {
        return canvasImage.getWidth();
    }

    public int getHeight() {
        return canvasImage.getHeight();
    }

    /** Returns whether anything can still be drawn. */
    public boolean clipRect(float left, float top, float right, float bottom) {
        canvas.clip(new Rectangle2D.Float(left, top, Math.max(0, right - left), Math.max(0, bottom - top)));
        return !canvas.getClipBounds().isEmpty();
    }

    public void drawText(@NonNull char[] text, int index, int count, float x, float y,
            @NonNull Paint paint) {
        drawText(new String(text, index, count), x, y, paint);
    }

    public void drawText(@NonNull String str, float x, float y, @NonNull Paint paint) {
        applyPaint(paint);
        AttributedString text = paint.getTypeface().createWithFallback(str);
        canvas.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_LCD_HRGB);
        // TODO: fix with fallback fonts
        GlyphVector glyphVector = paint.getTypeface().getFont().createGlyphVector(canvas.getFontRenderContext(), text.getIterator());
        Shape textShape = glyphVector.getOutline();
        switch (paint.getStyle()) {
            case FILL:
                canvas.drawString(text.getIterator(), x, y);
                break;
            case STROKE:
                save();
                translate(x, y);
                canvas.draw(textShape);
                restore();
                break;
            case FILL_AND_STROKE:
                save();
                translate(x, y);
                canvas.draw(textShape);
                canvas.fill(textShape);
                restore();
                break;
        }
    }

    public void drawText(@NonNull String text, int start, int end, float x, float y,
            @NonNull Paint paint) {
        drawText(text.substring(start, end), x, y, paint);
    }

    public void drawText(@NonNull CharSequence text, int start, int end, float x, float y,
            @NonNull Paint paint) {
        String str = text.subSequence(start, end).toString();
        drawText(str, x, y, paint);
    }

    public void drawRoundRect(@NonNull RectF rect, float rx, float ry, @NonNull Paint paint) {
        throw new RuntimeException("Stub!");
    }

    public void drawRoundRect(float left, float top, float right, float bottom, float rx, float ry,
            @NonNull Paint paint) {
        throw new RuntimeException("Stub!");
    }

    public void drawPath(@NonNull Path path, @NonNull Paint paint) {
        throw new RuntimeException("Stub!");
    }

    public void translate(float dx, float dy) {
        if (dx == 0.0f && dy == 0.0f) return;
        // TODO: check this, should translations stack?
        canvas.translate(dx, dy);
    }

    public void scale(float sx, float sy) {
        if (sx == 1.0f && sy == 1.0f) return;
        canvas.scale(sx, sy);
    }

    public final void scale(float sx, float sy, float px, float py) {
        if (sx == 1.0f && sy == 1.0f) return;
        translate(px, py);
        scale(sx, sy);
        translate(-px, -py);
    }

    public void rotate(float degrees) {
        if (degrees == 0.0f) return;
        canvas.rotate(degrees);
    }

    public final void rotate(float degrees, float px, float py) {
        if (degrees == 0.0f) return;
        canvas.rotate(degrees, px, py);
    }

    public int getSaveCount() {
        return savedStates.size();
    }

    public int save() {
        savedStates.add(new SavedState(canvas.getTransform(), canvas.getClip()));
        return getSaveCount();
    }

    public void restoreToCount(int saveCount) {
        if (saveCount < 1) {
            throw new IllegalArgumentException(
                    "Underflow in restoreToCount - more restores than saves");
        }
        if (saveCount > getSaveCount()) {
            throw new IllegalArgumentException("Overflow in restoreToCount");

        }
        SavedState state = savedStates.get(saveCount - 1);
        // The clip was read in the coordinates of its own transform, so the transform goes first.
        canvas.setTransform(state.transform);
        canvas.setClip(state.clip);
        while (savedStates.size() >= saveCount) {
            savedStates.remove(savedStates.size() - 1);
        }
    }

    public void restore() {
        restoreToCount(getSaveCount());
    }

    public boolean getClipBounds(@NonNull Rect bounds) {
        Rectangle r = canvas.getClipBounds();
        if (r == null) {
            bounds.left = 0;
            bounds.top = 0;
            bounds.right = canvasImage.getWidth();
            bounds.bottom = canvasImage.getHeight();
            return true;
        }
        bounds.left = r.x;
        bounds.top = r.y;
        bounds.right = r.x + r.width;
        bounds.bottom = r.y + r.height;
        return r.width != 0 && r.height != 0;
    }

    public void drawColor(@ColorInt int colorInt) {
        java.awt.Color color = Color.valueOf(colorInt).toJavaColor();
        canvas.setColor(color);
        canvas.fillRect(0, 0, canvasImage.getWidth(), canvasImage.getHeight());
    }

    public void drawColor(@ColorLong long colorLong) {
        java.awt.Color color = Color.valueOf(colorLong).toJavaColor();
        canvas.setColor(color);
        canvas.fillRect(0, 0, canvasImage.getWidth(), canvasImage.getHeight());
    }

    private static final class SavedState {
        final AffineTransform transform;
        final Shape clip;

        SavedState(AffineTransform transform, Shape clip) {
            this.transform = transform;
            this.clip = clip;
        }
    }

    private void applyPaint(Paint paint) {
        canvas.setFont(paint.getTypeface().getFont());
        java.awt.Color color = Color.valueOf(paint.getColorLong()).toJavaColor();
        canvas.setColor(color);
        canvas.setStroke(new BasicStroke(paint.getStrokeWidth(), BasicStroke.CAP_ROUND, BasicStroke.JOIN_ROUND));
        if (paint.isAntiAlias()) {
            canvas.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        } else {
            canvas.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_OFF);
        }
        if (paint.isDither()) {
            canvas.setRenderingHint(RenderingHints.KEY_DITHERING, RenderingHints.VALUE_DITHER_ENABLE);
        } else {
            canvas.setRenderingHint(RenderingHints.KEY_DITHERING, RenderingHints.VALUE_DITHER_DISABLE);
        }
        // TODO: use more from paint?
    }
}
