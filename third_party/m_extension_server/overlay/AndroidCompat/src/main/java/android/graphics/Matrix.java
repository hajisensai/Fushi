package android.graphics;

import java.awt.geom.AffineTransform;

/** The affine part of Android's Matrix, on top of {@link AffineTransform}. */
public class Matrix {
    private final AffineTransform transform = new AffineTransform();

    public Matrix() {
    }

    public Matrix(Matrix src) {
        set(src);
    }

    AffineTransform toAffineTransform() {
        return new AffineTransform(transform);
    }

    public boolean isIdentity() {
        return transform.isIdentity();
    }

    public void reset() {
        transform.setToIdentity();
    }

    public void set(Matrix src) {
        if (src == null) {
            reset();
        } else {
            transform.setTransform(src.transform);
        }
    }

    public void setTranslate(float dx, float dy) {
        transform.setToTranslation(dx, dy);
    }

    public void setScale(float sx, float sy) {
        transform.setToScale(sx, sy);
    }

    public void setScale(float sx, float sy, float px, float py) {
        transform.setTransform(scaling(sx, sy, px, py));
    }

    public void setRotate(float degrees) {
        transform.setToRotation(Math.toRadians(degrees));
    }

    public void setRotate(float degrees, float px, float py) {
        transform.setToRotation(Math.toRadians(degrees), px, py);
    }

    // preX: this * X, the new step runs before the ones already recorded.

    public boolean preTranslate(float dx, float dy) {
        return pre(AffineTransform.getTranslateInstance(dx, dy));
    }

    public boolean preScale(float sx, float sy) {
        return pre(AffineTransform.getScaleInstance(sx, sy));
    }

    public boolean preScale(float sx, float sy, float px, float py) {
        return pre(scaling(sx, sy, px, py));
    }

    public boolean preRotate(float degrees) {
        return pre(AffineTransform.getRotateInstance(Math.toRadians(degrees)));
    }

    public boolean preRotate(float degrees, float px, float py) {
        return pre(AffineTransform.getRotateInstance(Math.toRadians(degrees), px, py));
    }

    public boolean preConcat(Matrix other) {
        return pre(other.toAffineTransform());
    }

    // postX: X * this, the new step runs after the ones already recorded.

    public boolean postTranslate(float dx, float dy) {
        return post(AffineTransform.getTranslateInstance(dx, dy));
    }

    public boolean postScale(float sx, float sy) {
        return post(AffineTransform.getScaleInstance(sx, sy));
    }

    public boolean postScale(float sx, float sy, float px, float py) {
        return post(scaling(sx, sy, px, py));
    }

    public boolean postRotate(float degrees) {
        return post(AffineTransform.getRotateInstance(Math.toRadians(degrees)));
    }

    public boolean postRotate(float degrees, float px, float py) {
        return post(AffineTransform.getRotateInstance(Math.toRadians(degrees), px, py));
    }

    public boolean postConcat(Matrix other) {
        return post(other.toAffineTransform());
    }

    private boolean pre(AffineTransform step) {
        transform.concatenate(step);
        return true;
    }

    private boolean post(AffineTransform step) {
        transform.preConcatenate(step);
        return true;
    }

    private static AffineTransform scaling(float sx, float sy, float px, float py) {
        AffineTransform result = AffineTransform.getTranslateInstance(px, py);
        result.scale(sx, sy);
        result.translate(-px, -py);
        return result;
    }

    @Override
    public boolean equals(Object o) {
        return o instanceof Matrix && transform.equals(((Matrix) o).transform);
    }

    @Override
    public int hashCode() {
        return transform.hashCode();
    }
}
