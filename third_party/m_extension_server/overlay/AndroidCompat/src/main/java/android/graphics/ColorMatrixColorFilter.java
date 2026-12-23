package android.graphics;

public class ColorMatrixColorFilter extends ColorFilter {
    private final float[] m;

    public ColorMatrixColorFilter(ColorMatrix matrix) {
        this(matrix.getArray());
    }

    public ColorMatrixColorFilter(float[] array) {
        if (array.length < 20) {
            throw new ArrayIndexOutOfBoundsException();
        }
        m = array.clone();
    }

    @Override
    int filter(int argb) {
        int r = (argb >> 16) & 0xFF;
        int g = (argb >> 8) & 0xFF;
        int b = argb & 0xFF;
        int a = argb >>> 24;
        return channel(15, r, g, b, a) << 24
                | channel(0, r, g, b, a) << 16
                | channel(5, r, g, b, a) << 8
                | channel(10, r, g, b, a);
    }

    private int channel(int row, int r, int g, int b, int a) {
        float value = m[row] * r + m[row + 1] * g + m[row + 2] * b + m[row + 3] * a + m[row + 4];
        return Math.max(0, Math.min(255, Math.round(value)));
    }
}
