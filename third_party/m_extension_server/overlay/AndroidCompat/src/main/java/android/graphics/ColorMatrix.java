package android.graphics;

/** 4x5 matrix over R, G, B, A (0..255) and a constant, row by row. */
public class ColorMatrix {
    private final float[] values = new float[20];

    public ColorMatrix() {
        reset();
    }

    public ColorMatrix(float[] src) {
        set(src);
    }

    public ColorMatrix(ColorMatrix src) {
        set(src);
    }

    public final float[] getArray() {
        return values;
    }

    public void reset() {
        java.util.Arrays.fill(values, 0f);
        values[0] = values[6] = values[12] = values[18] = 1f;
    }

    public void set(ColorMatrix src) {
        set(src.values);
    }

    public void set(float[] src) {
        System.arraycopy(src, 0, values, 0, values.length);
    }
}
