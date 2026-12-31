package dev.xisland.companion;

import java.math.BigInteger;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;

/**
 * 零依赖纯 Java RFC 8032 Ed25519 验签器（兼容 Android minSdk 26，不引入 BouncyCastle）。
 * 仅用于验证几十字节的更新清单签名，性能完全满足需求（单次约 1–3ms）。
 */
final class Ed25519Verifier {

    private static final BigInteger ZERO = BigInteger.ZERO;
    private static final BigInteger ONE = BigInteger.ONE;
    private static final BigInteger TWO = BigInteger.valueOf(2);
    private static final BigInteger P = TWO.pow(255).subtract(BigInteger.valueOf(19));
    private static final BigInteger L = TWO.pow(252)
            .add(new BigInteger("27742317777372353535851937790883648493"));
    private static final BigInteger D = BigInteger.valueOf(-121665)
            .multiply(BigInteger.valueOf(121666).modInverse(P)).mod(P);
    private static final BigInteger D2 = D.multiply(TWO).mod(P);
    private static final BigInteger SQRT_M1 = TWO.modPow(P.subtract(ONE).divide(BigInteger.valueOf(4)), P);
    private static final BigInteger EXP_P5_8 = P.subtract(BigInteger.valueOf(5)).divide(BigInteger.valueOf(8));

    private static final Point BASE = basePoint();

    private Ed25519Verifier() { }

    static boolean verify(byte[] message, byte[] signature, byte[] publicKey) {
        if (message == null || signature == null || publicKey == null) return false;
        if (signature.length != 64 || publicKey.length != 32) return false;

        try {
            byte[] rBytes = Arrays.copyOfRange(signature, 0, 32);
            byte[] sBytes = Arrays.copyOfRange(signature, 32, 64);

            BigInteger s = fromLittleEndian(sBytes);
            if (s.compareTo(ZERO) < 0 || s.compareTo(L) >= 0) return false;

            Point a = decodePoint(publicKey);
            Point r = decodePoint(rBytes);
            if (a == null || r == null) return false;

            MessageDigest sha512 = MessageDigest.getInstance("SHA-512");
            sha512.update(rBytes);
            sha512.update(publicKey);
            sha512.update(message);
            BigInteger k = fromLittleEndian(sha512.digest()).mod(L);

            Point left = scalarMul(BASE, s);
            Point right = pointAdd(r, scalarMul(a, k));
            return Arrays.equals(encodePoint(left), encodePoint(right));
        } catch (NoSuchAlgorithmException e) {
            return false;
        }
    }

    private static final class Point {
        final BigInteger x;
        final BigInteger y;
        final BigInteger z;
        final BigInteger t;

        Point(BigInteger x, BigInteger y, BigInteger z, BigInteger t) {
            this.x = x;
            this.y = y;
            this.z = z;
            this.t = t;
        }
    }

    private static final Point IDENTITY = new Point(ZERO, ONE, ONE, ZERO);

    private static Point basePoint() {
        BigInteger by = BigInteger.valueOf(4).multiply(BigInteger.valueOf(5).modInverse(P)).mod(P);
        BigInteger bx = recoverX(by, false);
        return new Point(bx, by, ONE, bx.multiply(by).mod(P));
    }

    private static BigInteger recoverX(BigInteger y, boolean sign) {
        if (y.compareTo(P) >= 0) return null;
        BigInteger y2 = y.multiply(y).mod(P);
        BigInteger u = y2.subtract(ONE).mod(P);
        BigInteger v = D.multiply(y2).add(ONE).mod(P);
        BigInteger v3 = v.multiply(v).mod(P).multiply(v).mod(P);
        BigInteger v7 = v3.multiply(v3).mod(P).multiply(v).mod(P);
        BigInteger x = u.multiply(v3).mod(P).multiply(u.multiply(v7).mod(P).modPow(EXP_P5_8, P)).mod(P);
        BigInteger check = v.multiply(x).mod(P).multiply(x).mod(P);
        if (check.equals(u.negate().mod(P))) {
            x = x.multiply(SQRT_M1).mod(P);
            check = v.multiply(x).mod(P).multiply(x).mod(P);
        }
        if (!check.equals(u)) return null;
        if (x.equals(ZERO) && sign) return null;
        if (x.testBit(0) != sign) x = P.subtract(x);
        return x;
    }

    private static Point decodePoint(byte[] encoded) {
        if (encoded.length != 32) return null;
        byte[] copy = encoded.clone();
        boolean sign = (copy[31] & 0x80) != 0;
        copy[31] &= 0x7f;
        BigInteger y = fromLittleEndian(copy);
        BigInteger x = recoverX(y, sign);
        if (x == null) return null;
        return new Point(x, y, ONE, x.multiply(y).mod(P));
    }

    private static byte[] encodePoint(Point p) {
        BigInteger invZ = p.z.modInverse(P);
        BigInteger x = p.x.multiply(invZ).mod(P);
        BigInteger y = p.y.multiply(invZ).mod(P);
        byte[] out = toLittleEndian32(y);
        if (x.testBit(0)) out[31] |= (byte) 0x80;
        return out;
    }

    private static Point pointAdd(Point a, Point b) {
        BigInteger aa = a.y.subtract(a.x).multiply(b.y.subtract(b.x)).mod(P);
        BigInteger bb = a.y.add(a.x).multiply(b.y.add(b.x)).mod(P);
        BigInteger cc = a.t.multiply(D2).mod(P).multiply(b.t).mod(P);
        BigInteger dd = TWO.multiply(a.z).mod(P).multiply(b.z).mod(P);
        BigInteger e = bb.subtract(aa).mod(P);
        BigInteger f = dd.subtract(cc).mod(P);
        BigInteger g = dd.add(cc).mod(P);
        BigInteger h = bb.add(aa).mod(P);
        return new Point(
                e.multiply(f).mod(P),
                g.multiply(h).mod(P),
                f.multiply(g).mod(P),
                e.multiply(h).mod(P)
        );
    }

    private static Point scalarMul(Point point, BigInteger scalar) {
        Point result = IDENTITY;
        Point addend = point;
        for (int i = 0; i < scalar.bitLength(); i++) {
            if (scalar.testBit(i)) {
                result = pointAdd(result, addend);
            }
            addend = pointAdd(addend, addend);
        }
        return result;
    }

    private static BigInteger fromLittleEndian(byte[] bytes) {
        byte[] be = new byte[bytes.length];
        for (int i = 0; i < bytes.length; i++) {
            be[i] = bytes[bytes.length - 1 - i];
        }
        return new BigInteger(1, be);
    }

    private static byte[] toLittleEndian32(BigInteger value) {
        byte[] be = value.mod(P).toByteArray();
        byte[] out = new byte[32];
        int count = Math.min(32, be.length);
        for (int i = 0; i < count; i++) {
            out[i] = be[be.length - 1 - i];
        }
        return out;
    }
}
