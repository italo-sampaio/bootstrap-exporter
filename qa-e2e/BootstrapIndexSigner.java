import org.ethereum.crypto.ECKey;
import org.ethereum.crypto.HashUtil;
import org.bouncycastle.util.encoders.Hex;

import java.io.BufferedInputStream;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.MessageDigest;

/**
 * Builds the signed bootstrap index the rskj node import flow expects, for a locally-produced
 * bootstrap-data.zip. Generates TWO secp256k1 trusted keys (the importer forces a minimum of 2
 * verifications), signs SHA-256(zip) with each, and writes one index.json per key under its
 * uncompressed-pubkey directory. Prints the two pubkeys + the hash for the node config.
 *
 * args: <zip-path> <height> <out-docroot> [db-suffix=bootstrap-data.zip]
 */
public class BootstrapIndexSigner {
    public static void main(String[] args) throws Exception {
        Path zip = Paths.get(args[0]);
        long height = Long.parseLong(args[1]);
        Path out = Paths.get(args[2]);
        String db = args.length > 3 ? args[3] : "bootstrap-data.zip";

        MessageDigest md = HashUtil.makeMessageDigest();
        try (InputStream in = new BufferedInputStream(Files.newInputStream(zip), 1 << 16)) {
            byte[] buf = new byte[1 << 16];
            for (int r = in.read(buf); r >= 0; r = in.read(buf)) {
                md.update(buf, 0, r);
            }
        }
        byte[] hash = md.digest();
        String hashHex = Hex.toHexString(hash);

        StringBuilder keys = new StringBuilder();
        for (int i = 0; i < 2; i++) {
            ECKey k = new ECKey();
            String pub = Hex.toHexString(k.getPubKey());
            ECKey.ECDSASignature sig = k.sign(hash);
            String r = Hex.toHexString(sig.r.toByteArray());
            String s = Hex.toHexString(sig.s.toByteArray());
            Path dir = out.resolve(pub);
            Files.createDirectories(dir);
            String json = "{\"dbs\":[{\"height\":" + height + ",\"date\":\"2026-06-22\",\"db\":\"" + db
                    + "\",\"hash\":\"" + hashHex + "\",\"sig\":{\"r\":\"" + r + "\",\"s\":\"" + s + "\"}}]}";
            Files.write(dir.resolve("index.json"), json.getBytes());
            keys.append(pub).append('\n');
        }
        System.out.println("HASH=" + hashHex);
        System.out.print("KEYS=\n" + keys);
    }
}
