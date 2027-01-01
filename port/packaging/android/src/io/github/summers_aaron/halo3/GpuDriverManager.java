package io.github.summers_aaron.halo3;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ContentResolver;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Process;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.ScrollView;
import android.widget.TextView;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.zip.*;
import org.json.JSONException;
import org.json.JSONObject;

// Manages rootless custom Android Vulkan drivers (standard AdrenoTools / Mesa Turnip .zip format).
// All driver binaries are extracted into app-private internal storage (filesDir/gpu_drivers/) so
// Bionic's dynamic linker can map them via an isolated linker namespace on Android API 28-36.
final class GpuDriverManager {
    private static final long MAX_ZIP_BYTES = 256L * 1024 * 1024;
    private static final long MAX_EXTRACTED_BYTES = 256L * 1024 * 1024;
    private static final int MAX_ZIP_ENTRIES = 64;
    private static final int MAX_META_BYTES = 128 * 1024;

    private static final int TEXT = 0xffedf4f8;
    private static final int MUTED = 0xffb2c2cf;
    private static final int CYAN = 0xff9ddcef;

    static final class DriverInfo {
        final String id;
        final String name;
        final String driverVersion;
        final String vendor;
        final String author;
        final String description;
        final String libraryName;
        final int minApi;
        final File dir;
        final long importedAt;

        DriverInfo(String id, String name, String driverVersion, String vendor, String author,
                   String description, String libraryName, int minApi, File dir, long importedAt) {
            this.id = id;
            this.name = name;
            this.driverVersion = driverVersion;
            this.vendor = vendor;
            this.author = author;
            this.description = description;
            this.libraryName = libraryName;
            this.minApi = minApi;
            this.dir = dir;
            this.importedAt = importedAt;
        }

        String shortLabel() {
            if (!driverVersion.isEmpty() && !name.contains(driverVersion))
                return name + " (" + driverVersion + ")";
            return name;
        }

        String subtitle() {
            List<String> parts = new ArrayList<>();
            if (!driverVersion.isEmpty()) parts.add("v" + driverVersion.replaceFirst("^[vV]", ""));
            if (!vendor.isEmpty()) parts.add(vendor);
            if (!author.isEmpty()) parts.add("by " + author);
            if (!libraryName.isEmpty()) parts.add(libraryName);
            return join(" · ", parts);
        }
    }

    private GpuDriverManager() {}

    private static File rootDir(Context context) {
        return new File(context.getApplicationContext().getFilesDir(), "gpu_drivers");
    }

    private static File driversDir(Context context) {
        return new File(rootDir(context), "drivers");
    }

    private static File activeConf(Context context) {
        return new File(rootDir(context), "active.conf");
    }

    private static File bootGuardFile(Context context) {
        return new File(rootDir(context), "pending.boot");
    }

    private static File fallbackNoticeFile(Context context) {
        return new File(rootDir(context), "last_fallback.txt");
    }

    static List<DriverInfo> listDrivers(Context context) {
        List<DriverInfo> list = new ArrayList<>();
        File base = driversDir(context);
        File[] children = base.listFiles();
        if (children == null) return list;
        for (File dir : children) {
            if (!dir.isDirectory() || dir.getName().startsWith(".")) continue;
            DriverInfo info = readDriverDir(dir);
            if (info != null) list.add(info);
        }
        Collections.sort(list, (a, b) -> Long.compare(b.importedAt, a.importedAt));
        return list;
    }

    static DriverInfo getActive(Context context) {
        Map<String, String> conf = readKeyValues(activeConf(context));
        String id = conf.get("id");
        if (id == null || id.isEmpty()) return null;
        File dir = new File(driversDir(context), id);
        DriverInfo info = readDriverDir(dir);
        if (info == null) {
            // Active driver directory was removed or corrupted; fall back cleanly.
            try { selectDriver(context, null); } catch (IOException ignored) {}
            return null;
        }
        return info;
    }

    static String getActiveLabel(Context context) {
        DriverInfo active = getActive(context);
        return active == null ? "System Default" : active.shortLabel();
    }

    static void selectDriver(Context context, String idOrNull) throws IOException {
        File conf = activeConf(context);
        Files.deleteIfExists(fallbackNoticeFile(context).toPath());
        if (idOrNull == null || idOrNull.isEmpty()) {
            Files.deleteIfExists(conf.toPath());
            applyEnvironment(context);
            return;
        }
        File dir = new File(driversDir(context), idOrNull);
        DriverInfo info = readDriverDir(dir);
        if (info == null) throw new IOException("Selected GPU driver could not be found.");
        File root = rootDir(context);
        if (!root.isDirectory() && !root.mkdirs())
            throw new IOException("Could not create GPU driver configuration folder.");
        String content = "id=" + sanitizeLine(info.id) + "\n"
                + "name=" + sanitizeLine(info.name) + "\n"
                + "version=" + sanitizeLine(info.driverVersion) + "\n"
                + "dir=" + sanitizeLine(info.dir.getAbsolutePath()) + "\n"
                + "library=" + sanitizeLine(info.libraryName) + "\n";
        atomicWrite(conf, content);
        applyEnvironment(context);
    }

    static void removeDriver(Context context, String id) throws IOException {
        if (id == null || id.isEmpty() || id.contains("/") || id.contains("\\") || id.contains(".."))
            throw new IOException("Invalid GPU driver identifier.");
        DriverInfo active = getActive(context);
        if (active != null && active.id.equals(id))
            selectDriver(context, null);
        deleteTree(new File(driversDir(context), id));
        deleteTree(new File(new File(rootDir(context), "redirect"), id));
    }

    // Configures native environment variables used by vulkan_driver_android.c across
    // the launcher, :prewarm, and :game processes.
    static void applyEnvironment(Context context) {
        Context app = context.getApplicationContext();
        ApplicationInfo ai = app.getApplicationInfo();
        String filesDir = app.getFilesDir().getAbsolutePath();
        String cacheDir = app.getCacheDir().getAbsolutePath();
        StringBuilder hookPaths = new StringBuilder();
        if (ai.nativeLibraryDir != null && !ai.nativeLibraryDir.isEmpty())
            hookPaths.append(ai.nativeLibraryDir);
        if (ai.sourceDir != null && !ai.sourceDir.isEmpty()) {
            if (hookPaths.length() > 0) hookPaths.append(':');
            hookPaths.append(ai.sourceDir).append("!/lib/arm64-v8a");
        }
        try {
            Os.setenv("HALO3_ANDROID_FILES_DIR", filesDir, true);
            Os.setenv("HALO3_ANDROID_CACHE_DIR", cacheDir, true);
            if (hookPaths.length() > 0)
                Os.setenv("HALO3_ANDROID_HOOK_PATHS", hookPaths.toString(), true);
            DriverInfo active = getActive(app);
            if (active != null) {
                Os.setenv("HALO3_GPU_DRIVER_ID", active.id, true);
                Os.setenv("HALO3_GPU_DRIVER_NAME", active.name, true);
                Os.setenv("HALO3_GPU_DRIVER_DIR", active.dir.getAbsolutePath(), true);
                Os.setenv("HALO3_GPU_DRIVER_LIB", active.libraryName, true);
            } else {
                Os.unsetenv("HALO3_GPU_DRIVER_ID");
                Os.unsetenv("HALO3_GPU_DRIVER_NAME");
                Os.unsetenv("HALO3_GPU_DRIVER_DIR");
                Os.unsetenv("HALO3_GPU_DRIVER_LIB");
            }
        } catch (ErrnoException e) {
            android.util.Log.w("Halo3", "Failed to apply GPU driver environment", e);
        }
    }

    // Writes a crash-guard sentinel before loading a custom driver. Cleared automatically
    // on probe/prewarm completion or after the first presented game frame.
    static void armCrashGuard(Context context, String stage) {
        DriverInfo active = getActive(context);
        if (active == null) return;
        File root = rootDir(context);
        if (!root.isDirectory() && !root.mkdirs()) return;
        String payload = "pid=" + Process.myPid() + "\n"
                + "stage=" + sanitizeLine(stage) + "\n"
                + "id=" + sanitizeLine(active.id) + "\n"
                + "name=" + sanitizeLine(active.name) + "\n";
        try {
            atomicWrite(bootGuardFile(context), payload);
        } catch (IOException e) {
            android.util.Log.w("Halo3", "Could not write GPU driver crash guard", e);
        }
    }

    static void clearCrashGuard(Context context, String expectedStage) {
        File guard = bootGuardFile(context);
        if (!guard.isFile()) return;
        if (expectedStage != null) {
            Map<String, String> map = readKeyValues(guard);
            String stage = map.get("stage");
            if (stage != null && !stage.equals(expectedStage)) return;
        }
        try { Files.deleteIfExists(guard.toPath()); } catch (IOException ignored) {}
    }

    // Checks if a custom driver crashed during startup or fell back to System Default.
    // Returns a user-facing status message if a recovery/fallback occurred, or null otherwise.
    static String checkAndRecover(Context context) {
        Context app = context.getApplicationContext();
        File guard = bootGuardFile(app);
        if (guard.isFile()) {
            Map<String, String> map = readKeyValues(guard);
            String stage = map.getOrDefault("stage", "");
            String name = map.getOrDefault("name", "Custom driver");
            int pid = -1;
            try { pid = Integer.parseInt(map.getOrDefault("pid", "-1")); }
            catch (NumberFormatException ignored) {}

            boolean crashed = "probe".equals(stage) || pid <= 0 || isProcessDead(pid);
            if (crashed) {
                try { Files.deleteIfExists(guard.toPath()); } catch (IOException ignored) {}
                try { selectDriver(app, null); } catch (IOException ignored) {}
                return "Custom GPU driver \"" + name + "\" crashed on startup and was reset to System Default.";
            }
        }

        File notice = fallbackNoticeFile(app);
        if (notice.isFile()) {
            try {
                String text = new String(Files.readAllBytes(notice.toPath()), StandardCharsets.UTF_8).trim();
                Files.deleteIfExists(notice.toPath());
                if (!text.isEmpty()) return text;
            } catch (IOException ignored) {}
        }
        return null;
    }

    private static boolean isProcessDead(int pid) {
        if (pid == Process.myPid()) return true; // Leftover from a crashed earlier run of this process.
        try {
            Os.kill(pid, 0);
            return false;
        } catch (ErrnoException e) {
            return e.errno == OsConstants.ESRCH;
        }
    }

    static DriverInfo importZip(Context context, Uri uri, DiscImport.Progress progress) throws IOException {
        Context app = context.getApplicationContext();
        File drivers = driversDir(app);
        if (!drivers.isDirectory() && !drivers.mkdirs())
            throw new IOException("Could not create GPU drivers directory.");

        File tmpZip = File.createTempFile("driver-", ".zip", app.getCacheDir());
        File staging = new File(drivers, ".import-" + UUID.randomUUID().toString().replace("-", ""));
        try {
            ContentResolver resolver = app.getContentResolver();
            try (InputStream in = resolver.openInputStream(uri);
                 OutputStream out = new FileOutputStream(tmpZip)) {
                if (in == null) throw new IOException("Could not open the selected driver archive.");
                byte[] buf = new byte[65536];
                long copied = 0;
                int n;
                while ((n = in.read(buf)) > 0) {
                    copied += n;
                    if (copied > MAX_ZIP_BYTES)
                        throw new IOException("GPU driver archive exceeds the 256 MiB limit.");
                    out.write(buf, 0, n);
                    progress.show("Reading GPU driver package", copied, -1);
                }
            }

            try (ZipFile zip = new ZipFile(tmpZip)) {
                ZipEntry metaEntry = findMetaJson(zip);
                if (metaEntry == null)
                    throw new IOException("Not a valid Android GPU driver package (missing meta.json).");
                String prefix = entryPrefix(metaEntry.getName());
                if (metaEntry.getSize() > MAX_META_BYTES)
                    throw new IOException("Driver meta.json is too large.");
                String metaText = readZipText(zip, metaEntry, MAX_META_BYTES);
                JSONObject meta;
                try {
                    meta = new JSONObject(metaText);
                } catch (JSONException e) {
                    throw new IOException("Driver meta.json could not be parsed.");
                }

                String name = meta.optString("name", "").trim();
                String libraryName = meta.optString("libraryName", "").trim();
                String driverVersion = meta.optString("driverVersion", "").trim();
                String vendor = meta.optString("vendor", "").trim();
                String author = meta.optString("author", "").trim();
                String description = meta.optString("description", "").trim();
                int minApi = meta.optInt("minApi", 0);

                if (name.isEmpty())
                    throw new IOException("Driver meta.json is missing a driver name.");
                if (libraryName.isEmpty() || libraryName.contains("/") || libraryName.contains("\\")
                        || libraryName.contains("..") || !libraryName.endsWith(".so"))
                    throw new IOException("Driver meta.json specifies an invalid libraryName.");
                if (minApi > 0 && Build.VERSION.SDK_INT < minApi)
                    throw new IOException("This driver requires Android API " + minApi
                            + " (this device is API " + Build.VERSION.SDK_INT + ").");

                if (!staging.mkdirs())
                    throw new IOException("Could not create temporary driver directory.");
                Path stagingRoot = staging.toPath().toRealPath();

                Enumeration<? extends ZipEntry> entries = zip.entries();
                int entryCount = 0;
                long totalExtracted = 0;
                byte[] buf = new byte[65536];
                while (entries.hasMoreElements()) {
                    ZipEntry entry = entries.nextElement();
                    if (++entryCount > MAX_ZIP_ENTRIES)
                        throw new IOException("GPU driver archive contains too many files.");
                    if (entry.isDirectory()) continue;

                    String rel = stripPrefix(entry.getName(), prefix);
                    if (rel == null || rel.isEmpty()) continue;
                    // Reject absolute paths, traversal, and nested subdirectories that aren't needed.
                    if (rel.startsWith("/") || rel.startsWith("\\") || rel.contains(".."))
                        throw new IOException("GPU driver archive contains an unsafe path.");

                    // Only extract meta.json and shared libraries (*.so / *.so.*).
                    String lower = rel.toLowerCase(Locale.ROOT);
                    boolean isMeta = lower.equals("meta.json");
                    boolean isLib = lower.endsWith(".so") || lower.contains(".so.");
                    if (!isMeta && !isLib) continue;

                    // Flatten lib/arm64-v8a/foo.so into driver root if packaged that way so
                    // ld_library_path finds all companion libraries directly.
                    String fileName = rel;
                    if (isLib && fileName.contains("/")) {
                        if (fileName.startsWith("lib/arm64-v8a/"))
                            fileName = fileName.substring("lib/arm64-v8a/".length());
                        else if (fileName.startsWith("lib/"))
                            continue; // Skip non-arm64 ABIs if multi-ABI archive.
                    }
                    if (fileName.contains("/") || fileName.contains("\\")) continue;

                    Path outPath = stagingRoot.resolve(fileName).normalize();
                    if (!outPath.startsWith(stagingRoot))
                        throw new IOException("GPU driver archive path escapes target directory.");

                    try (InputStream in = zip.getInputStream(entry);
                         OutputStream out = new FileOutputStream(outPath.toFile())) {
                        int n;
                        while ((n = in.read(buf)) > 0) {
                            totalExtracted += n;
                            if (totalExtracted > MAX_EXTRACTED_BYTES)
                                throw new IOException("Extracted GPU driver exceeds the 256 MiB limit.");
                            out.write(buf, 0, n);
                        }
                    }
                    progress.show("Extracting " + fileName, totalExtracted, -1);
                }

                File mainLib = new File(staging, libraryName);
                if (!mainLib.isFile())
                    throw new IOException("Driver archive is missing " + libraryName + ".");
                validateArm64SharedObject(mainLib, libraryName);

                // Normalize meta.json inside the driver directory with import timestamp.
                JSONObject storedMeta = new JSONObject();
                try {
                    storedMeta.put("schemaVersion", meta.optInt("schemaVersion", 1));
                    storedMeta.put("name", name);
                    storedMeta.put("driverVersion", driverVersion);
                    storedMeta.put("vendor", vendor);
                    storedMeta.put("author", author);
                    storedMeta.put("description", description);
                    storedMeta.put("libraryName", libraryName);
                    storedMeta.put("minApi", minApi);
                    storedMeta.put("importedAt", System.currentTimeMillis());
                } catch (JSONException e) {
                    throw new IOException(e);
                }
                Files.write(new File(staging, "meta.json").toPath(),
                        storedMeta.toString().getBytes(StandardCharsets.UTF_8));

                // Harden extracted .so files as read-only for W^X hygiene on Android 14/15.
                File[] extracted = staging.listFiles();
                if (extracted != null) {
                    for (File f : extracted) {
                        if (f.isFile() && (f.getName().endsWith(".so") || f.getName().contains(".so."))) {
                            f.setReadable(true, true);
                            f.setWritable(false, false);
                        }
                    }
                }

                String id = makeDriverId(name, driverVersion);
                File dest = new File(drivers, id);
                int suffix = 2;
                while (dest.exists()) {
                    dest = new File(drivers, id + "-" + suffix++);
                }
                Files.move(staging.toPath(), dest.toPath(), StandardCopyOption.ATOMIC_MOVE);
                selectDriver(app, dest.getName());
                return readDriverDir(dest);
            }
        } catch (ZipException e) {
            throw new IOException("The selected file is not a valid .zip GPU driver archive.");
        } finally {
            try { Files.deleteIfExists(tmpZip.toPath()); } catch (IOException ignored) {}
            if (staging.exists()) {
                try { deleteTree(staging); } catch (IOException ignored) {}
            }
        }
    }

    // Displays a clean dialog for installing, selecting, and removing custom Vulkan drivers.
    static void showManagerDialog(Activity activity, Runnable onPickZip, Runnable onChanged) {
        final float density = activity.getResources().getDisplayMetrics().density;
        final List<DriverInfo> drivers = listDrivers(activity);
        final DriverInfo active = getActive(activity);
        final String[] selectedId = { active == null ? "" : active.id };

        LinearLayout container = new LinearLayout(activity);
        container.setOrientation(LinearLayout.VERTICAL);
        int padX = Math.round(20 * density);
        int padY = Math.round(8 * density);
        container.setPadding(padX, padY, padX, padY);

        TextView intro = new TextView(activity);
        intro.setText("Load a custom Android Vulkan driver (.zip with meta.json, such as Mesa Turnip). "
                + "If a custom driver fails or crashes on startup, Halo 3 automatically resets to System Default.");
        intro.setTextColor(MUTED);
        intro.setTextSize(13);
        intro.setPadding(0, 0, 0, Math.round(10 * density));
        container.addView(intro);

        TextView activeHeading = new TextView(activity);
        activeHeading.setText("ACTIVE DRIVER");
        activeHeading.setTextColor(CYAN);
        activeHeading.setTextSize(12);
        activeHeading.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        activeHeading.setPadding(0, Math.round(4 * density), 0, Math.round(6 * density));
        container.addView(activeHeading);

        final List<RadioButton> radios = new ArrayList<>();
        final AlertDialog[] dialogRef = new AlertDialog[1];

        // System Default option
        addDriverRow(activity, container, radios, "System Default",
                "Built-in Android Vulkan driver for this device",
                selectedId[0].isEmpty(), density, null, () -> {
                    selectedId[0] = "";
                    try {
                        selectDriver(activity, null);
                        onChanged.run();
                    } catch (IOException e) {
                        showAlert(activity, LauncherModel.error(e));
                    }
                });

        for (final DriverInfo info : drivers) {
            boolean isSelected = info.id.equals(selectedId[0]);
            String sub = info.subtitle();
            if (!info.description.isEmpty())
                sub = sub.isEmpty() ? info.description : (sub + "\n" + info.description);
            addDriverRow(activity, container, radios, info.name, sub, isSelected, density,
                    () -> new AlertDialog.Builder(activity)
                            .setTitle("Remove GPU driver")
                            .setMessage("Remove \"" + info.name + "\" from Halo 3?")
                            .setNegativeButton("Cancel", null)
                            .setPositiveButton("Remove", (d, which) -> {
                                try {
                                    removeDriver(activity, info.id);
                                    if (dialogRef[0] != null) dialogRef[0].dismiss();
                                    onChanged.run();
                                    showManagerDialog(activity, onPickZip, onChanged);
                                } catch (IOException e) {
                                    showAlert(activity, LauncherModel.error(e));
                                }
                            }).show(),
                    () -> {
                        selectedId[0] = info.id;
                        try {
                            selectDriver(activity, info.id);
                            onChanged.run();
                        } catch (IOException e) {
                            showAlert(activity, LauncherModel.error(e));
                        }
                    });
        }

        ScrollView scroll = new ScrollView(activity);
        scroll.addView(container);

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle("GPU Driver")
                .setView(scroll)
                .setNeutralButton("Install driver (.zip)", (d, w) -> onPickZip.run())
                .setPositiveButton("Done", null)
                .create();
        dialogRef[0] = dialog;
        dialog.show();
    }

    private static void addDriverRow(Activity activity, LinearLayout parent, List<RadioButton> radios,
                                     String title, String subtitle, boolean checked,
                                     float density, Runnable onRemove, Runnable onSelect) {
        LinearLayout row = new LinearLayout(activity);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(0, Math.round(6 * density), 0, Math.round(6 * density));

        RadioButton radio = new RadioButton(activity);
        radio.setChecked(checked);
        radio.setFocusable(false);
        radios.add(radio);

        LinearLayout textCol = new LinearLayout(activity);
        textCol.setOrientation(LinearLayout.VERTICAL);
        textCol.setPadding(Math.round(6 * density), 0, Math.round(6 * density), 0);

        TextView titleView = new TextView(activity);
        titleView.setText(title);
        titleView.setTextColor(TEXT);
        titleView.setTextSize(15);
        titleView.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        textCol.addView(titleView);

        if (subtitle != null && !subtitle.isEmpty()) {
            TextView subView = new TextView(activity);
            subView.setText(subtitle);
            subView.setTextColor(MUTED);
            subView.setTextSize(12);
            textCol.addView(subView);
        }

        Runnable selectAction = () -> {
            for (RadioButton r : radios) r.setChecked(r == radio);
            onSelect.run();
        };
        radio.setOnClickListener(v -> selectAction.run());
        textCol.setOnClickListener(v -> selectAction.run());

        row.addView(radio);
        row.addView(textCol, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));

        if (onRemove != null) {
            Button removeBtn = new Button(activity, null, android.R.attr.borderlessButtonStyle);
            removeBtn.setText("Remove");
            removeBtn.setAllCaps(false);
            removeBtn.setTextSize(13);
            removeBtn.setTextColor(0xffe57373);
            removeBtn.setMinWidth(0);
            removeBtn.setMinimumWidth(0);
            removeBtn.setOnClickListener(v -> onRemove.run());
            row.addView(removeBtn);
        }

        parent.addView(row);
    }

    private static void showAlert(Activity activity, String message) {
        new AlertDialog.Builder(activity).setMessage(message).setPositiveButton("Close", null).show();
    }

    private static DriverInfo readDriverDir(File dir) {
        if (dir == null || !dir.isDirectory()) return null;
        File metaFile = new File(dir, "meta.json");
        if (!metaFile.isFile()) return null;
        try {
            String text = new String(Files.readAllBytes(metaFile.toPath()), StandardCharsets.UTF_8);
            JSONObject meta = new JSONObject(text);
            String name = meta.optString("name", "").trim();
            String libraryName = meta.optString("libraryName", "").trim();
            if (name.isEmpty() || libraryName.isEmpty()) return null;
            if (!new File(dir, libraryName).isFile()) return null;
            return new DriverInfo(
                    dir.getName(),
                    name,
                    meta.optString("driverVersion", "").trim(),
                    meta.optString("vendor", "").trim(),
                    meta.optString("author", "").trim(),
                    meta.optString("description", "").trim(),
                    libraryName,
                    meta.optInt("minApi", 0),
                    dir,
                    meta.optLong("importedAt", dir.lastModified()));
        } catch (IOException | JSONException e) {
            return null;
        }
    }

    private static void validateArm64SharedObject(File file, String label) throws IOException {
        byte[] header = new byte[20];
        try (InputStream in = new FileInputStream(file)) {
            int off = 0;
            while (off < header.length) {
                int n = in.read(header, off, header.length - off);
                if (n <= 0) break;
                off += n;
            }
            if (off < header.length)
                throw new IOException("Driver library (" + label + ") is truncated or invalid.");
        }
        boolean magic = header[0] == 0x7f && header[1] == 'E' && header[2] == 'L' && header[3] == 'F';
        int eiClass = header[4] & 0xff; // 2 = ELFCLASS64
        int eiData = header[5] & 0xff;  // 1 = ELFDATA2LSB
        int eType = (header[16] & 0xff) | ((header[17] & 0xff) << 8);    // 3 = ET_DYN
        int eMachine = (header[18] & 0xff) | ((header[19] & 0xff) << 8); // 183 = EM_AARCH64
        if (!magic || eiClass != 2 || eiData != 1 || eType != 3 || eMachine != 183) {
            throw new IOException("Driver library (" + label + ") is not a valid 64-bit ARM Android shared library.");
        }
    }

    private static ZipEntry findMetaJson(ZipFile zip) {
        ZipEntry exact = zip.getEntry("meta.json");
        if (exact != null && !exact.isDirectory()) return exact;
        Enumeration<? extends ZipEntry> entries = zip.entries();
        ZipEntry found = null;
        while (entries.hasMoreElements()) {
            ZipEntry e = entries.nextElement();
            if (e.isDirectory()) continue;
            String n = e.getName();
            if (n.equalsIgnoreCase("meta.json")) return e;
            if (n.endsWith("/meta.json") && n.indexOf('/') == n.lastIndexOf('/')) {
                if (found != null) return null; // Ambiguous multiple nested meta.json files.
                found = e;
            }
        }
        return found;
    }

    private static String entryPrefix(String metaName) {
        int slash = metaName.lastIndexOf('/');
        return slash < 0 ? "" : metaName.substring(0, slash + 1);
    }

    private static String stripPrefix(String name, String prefix) {
        if (prefix.isEmpty()) return name;
        return name.startsWith(prefix) ? name.substring(prefix.length()) : null;
    }

    private static String readZipText(ZipFile zip, ZipEntry entry, int limit) throws IOException {
        try (InputStream in = zip.getInputStream(entry);
             ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buf = new byte[4096];
            int total = 0, n;
            while ((n = in.read(buf)) > 0) {
                total += n;
                if (total > limit) throw new IOException("Driver metadata exceeds size limit.");
                out.write(buf, 0, n);
            }
            return new String(out.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    private static String makeDriverId(String name, String version) {
        String raw = (name + (version.isEmpty() ? "" : "-" + version)).toLowerCase(Locale.ROOT);
        String slug = raw.replaceAll("[^a-z0-9]+", "-").replaceAll("^-+|-+$", "");
        if (slug.isEmpty()) slug = "driver";
        if (slug.length() > 48) slug = slug.substring(0, 48).replaceAll("-+$", "");
        return slug;
    }

    private static Map<String, String> readKeyValues(File file) {
        Map<String, String> map = new HashMap<>();
        if (file == null || !file.isFile()) return map;
        try {
            List<String> lines = Files.readAllLines(file.toPath(), StandardCharsets.UTF_8);
            for (String line : lines) {
                int eq = line.indexOf('=');
                if (eq > 0) map.put(line.substring(0, eq).trim(), line.substring(eq + 1).trim());
            }
        } catch (IOException ignored) {}
        return map;
    }

    private static void atomicWrite(File target, String content) throws IOException {
        File parent = target.getParentFile();
        if (parent != null && !parent.isDirectory() && !parent.mkdirs())
            throw new IOException("Could not create folder " + parent.getAbsolutePath());
        File tmp = File.createTempFile(target.getName() + "-", ".tmp", parent);
        try {
            Files.write(tmp.toPath(), content.getBytes(StandardCharsets.UTF_8));
            Files.move(tmp.toPath(), target.toPath(),
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            try { Files.deleteIfExists(tmp.toPath()); } catch (IOException ignored) {}
        }
    }

    private static void deleteTree(File root) throws IOException {
        if (root == null || !root.exists()) return;
        if (root.isDirectory()) {
            root.setWritable(true, true);
            File[] children = root.listFiles();
            if (children != null) {
                for (File child : children) deleteTree(child);
            }
        } else {
            root.setWritable(true, true);
        }
        Files.deleteIfExists(root.toPath());
    }

    private static String sanitizeLine(String value) {
        return value == null ? "" : value.replace('\r', ' ').replace('\n', ' ').trim();
    }

    private static String join(String sep, List<String> items) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < items.size(); i++) {
            if (i > 0) sb.append(sep);
            sb.append(items.get(i));
        }
        return sb.toString();
    }
}
