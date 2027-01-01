package io.github.summers_aaron.halo3;

import android.content.ContentResolver;
import android.net.Uri;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.*;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import java.util.zip.ZipOutputStream;

// Exports and restores player saves, profiles, halo3.ini, and SlopBox Live accounts as a portable ZIP.
final class UserBackup {
    private static final int INI_LIMIT = 32768; // GameIni.LIMIT / port_config.c
    private static final int ACCOUNT_LIMIT = 262144;
    private static final long MAX_RESTORE_BYTES = 256L * 1024L * 1024L;
    private static final int MAX_RESTORE_FILES = 10000;

    private UserBackup() {}

    static int exportBackup(ContentResolver resolver, Uri dest, File filesDir, File userData,
            DiscImport.Progress progress) throws IOException {
        Map<String, File> entries = collectBackupFiles(filesDir, userData);
        if (entries.isEmpty())
            throw new IOException("No saves, settings, or profiles found to back up yet.");
        try (OutputStream out = resolver.openOutputStream(dest, "wt")) {
            if (out == null) throw new IOException("Cannot write to the selected location.");
            return exportZip(out, entries, progress);
        }
    }

    static int importBackup(ContentResolver resolver, Uri src, File filesDir, File userData,
            DiscImport.Progress progress) throws IOException {
        try (InputStream in = resolver.openInputStream(src)) {
            if (in == null) throw new IOException("Cannot open the selected backup ZIP.");
            return importZip(in, filesDir, userData, progress);
        }
    }

    static Map<String, File> collectBackupFiles(File filesDir, File userData) {
        Map<String, File> entries = new TreeMap<>();
        if (filesDir != null) {
            File ini = new File(filesDir, "halo3.ini");
            if (ini.isFile()) entries.put("halo3.ini", ini);
        }
        File dataDir = userData != null ? userData : filesDir;
        if (dataDir != null) {
            collectLiveAccounts(dataDir, entries);
            if (filesDir != null && !sameDir(filesDir, dataDir))
                collectLiveAccounts(filesDir, entries);
            collectTree(new File(dataDir, "profiles"), "profiles", entries);
            collectTree(new File(dataDir, "content"), "content", entries);
            File prefs = new File(new File(dataDir, "cache0"), "preferences.dat");
            if (prefs.isFile()) entries.put("cache0/preferences.dat", prefs);
        }
        return entries;
    }

    private static boolean sameDir(File a, File b) {
        try { return a.getCanonicalFile().equals(b.getCanonicalFile()); }
        catch (IOException e) { return a.getAbsoluteFile().equals(b.getAbsoluteFile()); }
    }

    private static void collectLiveAccounts(File dir, Map<String, File> entries) {
        File[] list = dir.listFiles();
        if (list == null) return;
        for (File f : list) {
            if (f.isFile() && isLiveAccountName(f.getName()) && !entries.containsKey(f.getName()))
                entries.put(f.getName(), f);
        }
    }

    private static void collectTree(File dir, String prefix, Map<String, File> entries) {
        if (!dir.isDirectory()) return;
        File[] children = dir.listFiles();
        if (children == null) return;
        Arrays.sort(children, Comparator.comparing(File::getName));
        for (File child : children) {
            String name = child.getName();
            if (name.equals(".") || name.equals("..") || name.endsWith(".tmp") || name.endsWith(".lock"))
                continue;
            String rel = prefix + "/" + name;
            if (child.isDirectory()) collectTree(child, rel, entries);
            else if (child.isFile()) entries.put(rel, child);
        }
    }

    static int exportZip(OutputStream rawOut, Map<String, File> entries,
            DiscImport.Progress progress) throws IOException {
        long total = 0;
        for (File f : entries.values()) total += f.length();
        long done = 0;
        byte[] buf = new byte[65536];
        int count = 0;
        try (ZipOutputStream zos = new ZipOutputStream(new BufferedOutputStream(rawOut), StandardCharsets.UTF_8)) {
            for (Map.Entry<String, File> item : entries.entrySet()) {
                String rel = item.getKey();
                File src = item.getValue();
                if (!src.isFile()) continue;
                ZipEntry ze = new ZipEntry(rel);
                ze.setTime(src.lastModified());
                zos.putNextEntry(ze);
                try (InputStream in = new FileInputStream(src)) {
                    int n;
                    while ((n = in.read(buf)) > 0) {
                        zos.write(buf, 0, n);
                        done += n;
                        progress.show(rel, done, total);
                    }
                }
                zos.closeEntry();
                count++;
            }
            zos.finish();
        }
        return count;
    }

    static int importZip(InputStream rawIn, File filesDir, File userData,
            DiscImport.Progress progress) throws IOException {
        if (filesDir == null) throw new IOException("App storage directory is unavailable.");
        File dataDir = userData != null ? userData : filesDir;
        File canonicalFiles = filesDir.getCanonicalFile();
        File canonicalData = dataDir.getCanonicalFile();
        byte[] buf = new byte[65536];
        long totalBytes = 0;
        int restored = 0;
        boolean restoredIni = false;

        try (ZipInputStream zis = new ZipInputStream(new BufferedInputStream(rawIn), StandardCharsets.UTF_8)) {
            ZipEntry entry;
            while ((entry = zis.getNextEntry()) != null) {
                if (entry.isDirectory()) { zis.closeEntry(); continue; }
                String rel = normalizeEntryPath(entry.getName());
                if (rel == null || !isAllowedRestorePath(rel)) {
                    zis.closeEntry();
                    continue;
                }
                if (restored >= MAX_RESTORE_FILES)
                    throw new IOException("Backup ZIP contains too many files.");
                boolean isIni = rel.equals("halo3.ini");
                File baseDir = isIni ? canonicalFiles : canonicalData;
                File target = resolveSafe(baseDir, rel);
                long maxEntry = isIni ? INI_LIMIT : isLiveAccountName(rel) ? ACCOUNT_LIMIT : MAX_RESTORE_BYTES;
                File parent = target.getParentFile();
                if (parent != null && !parent.isDirectory() && !parent.mkdirs())
                    throw new IOException("Cannot create directory for " + rel + ".");
                File tmp = new File(parent, target.getName() + ".restore.tmp");
                try {
                    long entryBytes = 0;
                    try (OutputStream out = new FileOutputStream(tmp)) {
                        int n;
                        while ((n = zis.read(buf)) > 0) {
                            entryBytes += n;
                            totalBytes += n;
                            if (entryBytes > maxEntry)
                                throw new IOException(rel + " exceeds the maximum allowed size.");
                            if (totalBytes > MAX_RESTORE_BYTES)
                                throw new IOException("Backup ZIP exceeds the 256 MiB restore limit.");
                            out.write(buf, 0, n);
                            progress.show(rel, totalBytes, -1);
                        }
                        out.flush();
                    }
                    Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING);
                } finally {
                    Files.deleteIfExists(tmp.toPath());
                }
                if (isIni) restoredIni = true;
                restored++;
                zis.closeEntry();
            }
        }
        if (restored == 0)
            throw new IOException("This ZIP does not contain Halo 3 saves, settings, or profiles.");
        if (restoredIni) sanitizeRestoredIni(new File(canonicalFiles, "halo3.ini"), canonicalFiles);
        return restored;
    }

    private static void sanitizeRestoredIni(File iniFile, File filesDir) throws IOException {
        if (!iniFile.isFile()) return;
        GameIni ini = new GameIni(iniFile);
        boolean dirty = false;
        for (String key : new String[]{"maps_dir", "shaders_pack", "userdata_dir"}) {
            String val = ini.get("paths", key, "").trim();
            if (val.isEmpty()) continue;
            File f = new File(val);
            if (!f.isAbsolute()) f = new File(filesDir, val);
            if (!f.exists()) {
                ini.set("paths", key, "");
                dirty = true;
            }
        }
        if (dirty) ini.save();
    }

    static String normalizeEntryPath(String raw) {
        if (raw == null || raw.isEmpty()) return null;
        if (raw.indexOf('\\') >= 0 || raw.startsWith("/")) return null;
        String s = raw;
        while (s.startsWith("./")) s = s.substring(2);
        if (s.isEmpty() || s.endsWith("/")) return null;
        String[] parts = s.split("/");
        for (String p : parts) {
            if (p.isEmpty() || p.equals(".") || p.equals("..") || p.length() > 255) return null;
            for (int i = 0; i < p.length(); i++) {
                char c = p.charAt(i);
                if (c < 0x20 || c == 0x7f) return null;
            }
        }
        if (s.endsWith(".tmp") || s.endsWith(".lock")) return null;
        return s;
    }

    static boolean isLiveAccountName(String name) {
        if (name == null || name.contains("/")) return false;
        return name.equals("live_account.json") ||
                (name.startsWith("live_account.") && name.endsWith(".json") && name.length() > "live_account..json".length());
    }

    static boolean isAllowedRestorePath(String rel) {
        return rel.equals("halo3.ini") ||
                isLiveAccountName(rel) ||
                rel.startsWith("profiles/") ||
                rel.startsWith("content/") ||
                rel.equals("cache0/preferences.dat");
    }

    private static File resolveSafe(File canonicalBase, String rel) throws IOException {
        File target = new File(canonicalBase, rel).getCanonicalFile();
        String basePath = canonicalBase.getPath();
        String prefix = basePath.endsWith(File.separator) ? basePath : basePath + File.separator;
        if (!target.getPath().startsWith(prefix))
            throw new IOException("Backup ZIP contains an unsafe path: " + rel);
        return target;
    }
}
