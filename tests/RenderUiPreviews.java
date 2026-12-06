import javax.imageio.ImageIO;
import java.awt.*;
import java.awt.geom.*;
import java.awt.image.BufferedImage;
import java.io.File;

/**
 * High-DPI (2x Retina) UI Preview Renderer accurately depicting the exact SwiftUI (`DashboardWindow.swift`
 * + `DroidLinkApp.swift` MenuContent) and Jetpack Compose (`DashboardScreen.kt` + `QrScannerSheet.kt` + `Theme.kt`)
 * layouts, hex palettes, components, and copy in DroidLink.
 */
public class RenderUiPreviews {

    public static void main(String[] args) throws Exception {
        File outDir = new File("/data/user/0/ai.antigem/files/home/projects/DroidLink/docs/previews");
        outDir.mkdirs();

        File macPng = new File(outDir, "macos_continuity_preview.png");
        File androidPng = new File(outDir, "android_compose_preview.png");

        renderMacOsPreview(macPng);
        renderAndroidPreview(androidPng);

        System.out.println("Rendered macOS preview:   " + macPng.getAbsolutePath() + " (" + macPng.length() + " bytes)");
        System.out.println("Rendered Android preview: " + androidPng.getAbsolutePath() + " (" + androidPng.length() + " bytes)");
    }

    private static void setupQuality(Graphics2D g) {
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON);
        g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY);
        g.setRenderingHint(RenderingHints.KEY_FRACTIONALMETRICS, RenderingHints.VALUE_FRACTIONALMETRICS_ON);
        g.setRenderingHint(RenderingHints.KEY_STROKE_CONTROL, RenderingHints.VALUE_STROKE_PURE);
    }

    private static void drawShadow(Graphics2D g, int x, int y, int w, int h, int radius, int layers, float maxAlpha) {
        for (int i = layers; i >= 1; i--) {
            float alpha = maxAlpha * (1f - (i / (float) (layers + 1))) * 0.35f;
            g.setColor(new Color(0f, 0f, 0f, Math.min(1f, alpha)));
            int spread = i * 3;
            g.fill(new RoundRectangle2D.Float(x - spread, y - spread / 2f + i * 2f, w + spread * 2, h + spread * 2, radius + spread, radius + spread));
        }
    }

    // =========================================================================
    // 1. macOS Sonoma/Sequoia Menu Bar Popover + SwiftUI Continuity Dashboard
    // =========================================================================
    private static void renderMacOsPreview(File target) throws Exception {
        int W = 2160, H = 1280;
        BufferedImage img = new BufferedImage(W, H, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = img.createGraphics();
        setupQuality(g);

        // macOS Sequoia Midnight-Emerald Desktop Wallpaper Gradient
        g.setPaint(new LinearGradientPaint(0, 0, W, H,
                new float[]{0f, 0.48f, 1f},
                new Color[]{new Color(0x091124), new Color(0x0E2344), new Color(0x063834)}));
        g.fillRect(0, 0, W, H);

        // Soft ambient glow orbs
        g.setPaint(new RadialGradientPaint(new Point2D.Float(450, 260), 650,
                new float[]{0f, 1f}, new Color[]{new Color(0x1D, 0x4E, 0xD8, 90), new Color(0, 0, 0, 0)}));
        g.fillRect(0, 0, W, H);
        g.setPaint(new RadialGradientPaint(new Point2D.Float(1720, 920), 680,
                new float[]{0f, 1f}, new Color[]{new Color(0x10, 0xB9, 0x81, 85), new Color(0, 0, 0, 0)}));
        g.fillRect(0, 0, W, H);

        // Top macOS System Menu Bar
        g.setColor(new Color(0x0F, 0x17, 0x2A, 210));
        g.fillRect(0, 0, W, 44);
        g.setColor(new Color(255, 255, 255, 30));
        g.drawLine(0, 44, W, 44);

        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 18));
        g.drawString("\uF8FF   Finder", 28, 29);
        g.setFont(new Font("SansSerif", Font.PLAIN, 17));
        g.setColor(new Color(255, 255, 255, 210));
        g.drawString("File    Edit    View    Go    Window    Help", 160, 29);

        // Right-side MenuBarExtra pill (DroidLink icon + "82%" live battery!)
        int pillX = 1600;
        g.setColor(new Color(0x34, 0xD3, 0x99, 55));
        g.fill(new RoundRectangle2D.Float(pillX, 6, 108, 32, 12, 12));
        g.setColor(new Color(0x34D399));
        g.draw(new RoundRectangle2D.Float(pillX, 6, 108, 32, 12, 12));
        // Mini phone glyph
        g.setColor(Color.WHITE);
        g.draw(new RoundRectangle2D.Float(pillX + 16, 11, 13, 22, 4, 4));
        g.fillRect(pillX + 20, 14, 5, 2);
        g.setFont(new Font("Monospaced", Font.BOLD, 16));
        g.drawString("82%", pillX + 38, 28);

        g.setFont(new Font("SansSerif", Font.PLAIN, 16));
        g.setColor(new Color(255, 255, 255, 220));
        g.drawString("Wi-Fi 5GHz     Sun Nov 29  1:35 AM", 1735, 28);

        // ============================================================
        // LEFT: Main SwiftUI DashboardWindow (`NavigationSplitView`)
        // ============================================================
        int winX = 64, winY = 92, winW = 1440, winH = 1110;
        drawShadow(g, winX, winY, winW, winH, 28, 12, 0.65f);

        // Window base (`#111827` dark vibrancy)
        Shape winClip = new RoundRectangle2D.Float(winX, winY, winW, winH, 26, 26);
        g.setColor(new Color(0x111827));
        g.fill(winClip);

        Graphics2D wg = (Graphics2D) g.create();
        wg.setClip(winClip);

        // Sidebar (`NavigationSplitView` left column, width 310)
        int sideW = 310;
        wg.setColor(new Color(0x0B111E));
        wg.fillRect(winX, winY, sideW, winH);
        wg.setColor(new Color(255, 255, 255, 22));
        wg.drawLine(winX + sideW, winY, winX + sideW, winY + winH);

        // macOS Window Traffic Lights
        Color[] lights = {new Color(0xFF5F57), new Color(0xFEBC2E), new Color(0x28C840)};
        for (int i = 0; i < 3; i++) {
            wg.setColor(lights[i]);
            wg.fill(new Ellipse2D.Float(winX + 26 + i * 28, winY + 24, 16, 16));
        }

        // Window Title
        wg.setColor(new Color(255, 255, 255, 160));
        wg.setFont(new Font("SansSerif", Font.BOLD, 15));
        wg.drawString("DroidLink — Continuity Ecosystem", winX + sideW + 36, winY + 38);
        wg.setColor(new Color(255, 255, 255, 18));
        wg.drawLine(winX + sideW, winY + 58, winX + winW, winY + 58);

        // Sidebar Items (`DashboardSection.allCases`)
        String[] navLabels = {
                "Overview",
                "AirDrop & Files",
                "Notifications & Calls",
                "Devices & Pairing",
                "Settings"
        };
        String[] navBadges = {"", "3", "2", "1", ""};
        for (int i = 0; i < navLabels.length; i++) {
            int itemY = winY + 86 + i * 54;
            if (i == 0) {
                wg.setColor(new Color(0x1D, 0x4E, 0xD8, 120));
                wg.fill(new RoundRectangle2D.Float(winX + 18, itemY, sideW - 36, 44, 12, 12));
                wg.setColor(new Color(0x60A5FA));
                wg.draw(new RoundRectangle2D.Float(winX + 18, itemY, sideW - 36, 44, 12, 12));
            }
            // Icon dot
            wg.setColor(i == 0 ? new Color(0x34D399) : new Color(0x94A3B8));
            wg.fill(new RoundRectangle2D.Float(winX + 34, itemY + 14, 16, 16, 6, 6));

            wg.setColor(i == 0 ? Color.WHITE : new Color(0xCBD5E1));
            wg.setFont(new Font("SansSerif", i == 0 ? Font.BOLD : Font.PLAIN, 17));
            wg.drawString(navLabels[i], winX + 64, itemY + 28);

            if (!navBadges[i].isEmpty()) {
                wg.setColor(new Color(0x1E293B));
                wg.fill(new RoundRectangle2D.Float(winX + sideW - 58, itemY + 11, 30, 22, 11, 11));
                wg.setColor(new Color(0x94A3B8));
                wg.setFont(new Font("SansSerif", Font.BOLD, 13));
                wg.drawString(navBadges[i], winX + sideW - 47, itemY + 27);
            }
        }

        // Sidebar bottom security badge
        wg.setColor(new Color(0x0F172A));
        wg.fill(new RoundRectangle2D.Float(winX + 18, winY + winH - 118, sideW - 36, 94, 14, 14));
        wg.setColor(new Color(0x34D399));
        wg.setFont(new Font("SansSerif", Font.BOLD, 13));
        wg.drawString("● Keychain X.509 Pinned", winX + 34, winY + winH - 86);
        wg.setColor(new Color(0x94A3B8));
        wg.setFont(new Font("Monospaced", Font.PLAIN, 12));
        wg.drawString("ECDSA P-256 · TLS 1.3", winX + 34, winY + winH - 62);
        wg.drawString("Zero Cloud · Local LAN/USB", winX + 34, winY + winH - 42);

        // Detail Content Area (`overviewPane` + live Dropzone & Transfers preview)
        int dx = winX + sideW + 38;
        int dw = winW - sideW - 76;
        int dy = winY + 86;

        wg.setColor(new Color(0x34D399));
        wg.setFont(new Font("SansSerif", Font.BOLD, 13));
        wg.drawString("DROIDLINK CONTINUITY", dx, dy);
        wg.setColor(Color.WHITE);
        wg.setFont(new Font("SansSerif", Font.BOLD, 28));
        wg.drawString("Your Android. Your Mac. One Ecosystem.", dx, dy + 34);

        // Refresh button top-right of detail pane
        wg.setColor(new Color(0x1E293B));
        wg.fill(new RoundRectangle2D.Float(dx + dw - 124, dy + 4, 124, 38, 12, 12));
        wg.setColor(new Color(0xE2E8F0));
        wg.setFont(new Font("SansSerif", Font.BOLD, 15));
        wg.drawString("↻  Refresh", dx + dw - 104, dy + 29);

        // 1. Connected Phone Card (`connectedPhoneCard`)
        int cardY = dy + 58;
        int cardH = 142;
        wg.setPaint(new LinearGradientPaint(dx, cardY, dx + dw, cardY + cardH,
                new float[]{0f, 1f}, new Color[]{new Color(0x192438), new Color(0x152E34)}));
        wg.fill(new RoundRectangle2D.Float(dx, cardY, dw, cardH, 22, 22));
        wg.setColor(new Color(0x34, 0xD3, 0x99, 90));
        wg.draw(new RoundRectangle2D.Float(dx, cardY, dw, cardH, 22, 22));

        // Phone gradient squircle avatar
        wg.setPaint(new LinearGradientPaint(dx + 24, cardY + 24, dx + 118, cardY + 118,
                new float[]{0f, 1f}, new Color[]{new Color(0x14B8A6), new Color(0x2563EB)}));
        wg.fill(new RoundRectangle2D.Float(dx + 24, cardY + 24, 94, 94, 22, 22));
        wg.setColor(Color.WHITE);
        wg.setStroke(new BasicStroke(3f));
        wg.draw(new RoundRectangle2D.Float(dx + 53, cardY + 40, 36, 62, 9, 9));
        wg.fillOval(dx + 69, cardY + 46, 4, 4);
        wg.setStroke(new BasicStroke(1f));

        wg.setColor(Color.WHITE);
        wg.setFont(new Font("SansSerif", Font.BOLD, 24));
        wg.drawString("Motorola G82 5G", dx + 142, cardY + 54);

        // USB Tunnel Pill Badge
        wg.setColor(new Color(0x10, 0xB9, 0x81, 55));
        wg.fill(new RoundRectangle2D.Float(dx + 360, cardY + 32, 136, 28, 14, 14));
        wg.setColor(new Color(0x34D399));
        wg.setFont(new Font("SansSerif", Font.BOLD, 14));
        wg.drawString("● USB Tunnel", dx + 378, cardY + 51);

        wg.setColor(new Color(0x94A3B8));
        wg.setFont(new Font("SansSerif", Font.PLAIN, 16));
        wg.drawString("Connected: Motorola G82 5G (USB Continuity + Wi-Fi Standby)", dx + 142, cardY + 84);
        wg.setColor(new Color(0x60A5FA));
        wg.setFont(new Font("Monospaced", Font.PLAIN, 14));
        wg.drawString("Mutual TLS 1.3 Pinned · 7 ms RTT · scrcpy 5.0.1 Ready (60 fps)", dx + 142, cardY + 112);

        // Right side of phone card: Battery % + Charging + Temperature
        wg.setColor(new Color(0x34D399));
        wg.setFont(new Font("Monospaced", Font.BOLD, 30));
        wg.drawString("⚡ 82%", dx + dw - 156, cardY + 58);
        wg.setColor(new Color(0xCBD5E1));
        wg.setFont(new Font("SansSerif", Font.PLAIN, 15));
        wg.drawString("Charging · USB-C", dx + dw - 156, cardY + 86);
        wg.setColor(new Color(0x94A3B8));
        wg.setFont(new Font("SansSerif", Font.PLAIN, 14));
        wg.drawString("31.4 °C · Cool", dx + dw - 156, cardY + 110);

        // 2. Incoming Call Continuity Banner (`activeCallBanner`)
        int callY = cardY + cardH + 20;
        int callH = 82;
        wg.setColor(new Color(0x06, 0x5F, 0x46, 95));
        wg.fill(new RoundRectangle2D.Float(dx, callY, dw, callH, 18, 18));
        wg.setColor(new Color(0x34D399));
        wg.draw(new RoundRectangle2D.Float(dx, callY, dw, callH, 18, 18));
        wg.setFont(new Font("SansSerif", Font.BOLD, 18));
        wg.setColor(Color.WHITE);
        wg.drawString("📞  Incoming Call on Android — Rohan Mehta (+91 98765 43210)", dx + 24, callY + 36);
        wg.setFont(new Font("SansSerif", Font.PLAIN, 14));
        wg.setColor(new Color(0xA7F3D0));
        wg.drawString("Caller ID synced via ContactsContract · Answer on handset or decline directly from Mac", dx + 24, callY + 61);

        // Answer / Decline buttons
        wg.setColor(new Color(0x10B981));
        wg.fill(new RoundRectangle2D.Float(dx + dw - 306, callY + 21, 168, 40, 12, 12));
        wg.setColor(new Color(0x022C22));
        wg.setFont(new Font("SansSerif", Font.BOLD, 14));
        wg.drawString("Answer on Phone", dx + dw - 286, callY + 46);

        wg.setColor(new Color(0xEF4444));
        wg.fill(new RoundRectangle2D.Float(dx + dw - 122, callY + 21, 98, 40, 12, 12));
        wg.setColor(Color.WHITE);
        wg.drawString("Decline", dx + dw - 98, callY + 46);

        // 3. 2x2 Quick Action Grid (`quickActionTile`)
        int gridY = callY + callH + 22;
        int tileW = (dw - 20) / 2;
        int tileH = 104;
        String[][] tiles = {
                {"Screen Mirroring (⌘M)", "Mirroring: Auto → Best (USB) · 60 fps", "#3B82F6"},
                {"Send Files to Android", "Encrypted TLS stream or Finder Share menu", "#14B8A6"},
                {"Browse Android Storage (⌘F)", "Drag & drop folders in /sdcard & Downloads", "#6366F1"},
                {"Universal Clipboard", "Bidirectional NSPasteboard ↔ Android active", "#A855F7"}
        };
        for (int i = 0; i < 4; i++) {
            int tx = dx + (i % 2) * (tileW + 20);
            int ty = gridY + (i / 2) * (tileH + 16);
            wg.setColor(new Color(0x1E293B));
            wg.fill(new RoundRectangle2D.Float(tx, ty, tileW, tileH, 18, 18));
            wg.setColor(new Color(255, 255, 255, 20));
            wg.draw(new RoundRectangle2D.Float(tx, ty, tileW, tileH, 18, 18));

            Color accent = Color.decode(tiles[i][2]);
            wg.setColor(new Color(accent.getRed(), accent.getGreen(), accent.getBlue(), 50));
            wg.fill(new RoundRectangle2D.Float(tx + 20, ty + 24, 54, 54, 14, 14));
            wg.setColor(accent);
            wg.fillOval(tx + 38, ty + 42, 18, 18);

            wg.setColor(Color.WHITE);
            wg.setFont(new Font("SansSerif", Font.BOLD, 18));
            wg.drawString(tiles[i][0], tx + 92, ty + 46);
            wg.setColor(new Color(0x94A3B8));
            wg.setFont(new Font("SansSerif", Font.PLAIN, 14));
            wg.drawString(tiles[i][1], tx + 92, ty + 73);
        }

        // 4. AirDrop-Style Finder File Dropzone + Verified SHA-256 Transfer Row
        int dropY = gridY + tileH * 2 + 38;
        int dropH = 158;
        wg.setColor(new Color(0x1D, 0x4E, 0xD8, 28));
        wg.fill(new RoundRectangle2D.Float(dx, dropY, dw, dropH, 20, 20));
        Stroke oldStroke = wg.getStroke();
        wg.setStroke(new BasicStroke(2.5f, BasicStroke.CAP_ROUND, BasicStroke.JOIN_ROUND, 0, new float[]{10f, 8f}, 0));
        wg.setColor(new Color(0x60A5FA));
        wg.draw(new RoundRectangle2D.Float(dx, dropY, dw, dropH, 20, 20));
        wg.setStroke(oldStroke);

        wg.setColor(Color.WHITE);
        wg.setFont(new Font("SansSerif", Font.BOLD, 19));
        String dropHeadline = "Drop files here from Finder to send instantly to Motorola G82 5G";
        wg.drawString(dropHeadline, dx + (dw - wg.getFontMetrics().stringWidth(dropHeadline)) / 2, dropY + 66);
        wg.setColor(new Color(0x94A3B8));
        wg.setFont(new Font("SansSerif", Font.PLAIN, 15));
        String dropSub = "Or right-click any file in Finder → Share → DroidLink · End-to-end TLS + SHA-256 verified";
        wg.drawString(dropSub, dx + (dw - wg.getFontMetrics().stringWidth(dropSub)) / 2, dropY + 98);

        // Recent Transfer Progress Card at bottom of window
        int xferY = dropY + dropH + 20;
        wg.setColor(new Color(0x1E293B));
        wg.fill(new RoundRectangle2D.Float(dx, xferY, dw, 112, 16, 16));
        wg.setColor(Color.WHITE);
        wg.setFont(new Font("SansSerif", Font.BOLD, 16));
        wg.drawString("↓ Receiving from Motorola G82 5G · IMG_20261129_MotoG82.jpg, Architecture_Spec.pdf", dx + 22, xferY + 36);
        wg.setColor(new Color(0x34D399));
        wg.setFont(new Font("SansSerif", Font.BOLD, 14));
        wg.drawString("✓ Verified (SHA-256 OK) · Saved to ~/Downloads", dx + 22, xferY + 90);
        // Progress bar
        wg.setColor(new Color(0x0F172A));
        wg.fill(new RoundRectangle2D.Float(dx + 22, xferY + 52, dw - 200, 12, 6, 6));
        wg.setColor(new Color(0x10B981));
        wg.fill(new RoundRectangle2D.Float(dx + 22, xferY + 52, dw - 200, 12, 6, 6));
        wg.setColor(new Color(0x334155));
        wg.fill(new RoundRectangle2D.Float(dx + dw - 156, xferY + 40, 134, 34, 10, 10));
        wg.setColor(Color.WHITE);
        wg.setFont(new Font("SansSerif", Font.BOLD, 13));
        wg.drawString("Show in Finder", dx + dw - 138, xferY + 62);

        wg.dispose();
        g.setColor(new Color(255, 255, 255, 35));
        g.draw(winClip);

        // ============================================================
        // RIGHT OVERLAY: Native macOS MenuBarExtra Dropdown (`MenuContent`)
        // ============================================================
        int menuX = 1545, menuY = 54, menuW = 555, menuH = 875;
        drawShadow(g, menuX, menuY, menuW, menuH, 22, 14, 0.75f);
        Shape menuShape = new RoundRectangle2D.Float(menuX, menuY, menuW, menuH, 20, 20);
        g.setColor(new Color(0x18, 0x22, 0x35, 246));
        g.fill(menuShape);
        g.setColor(new Color(255, 255, 255, 45));
        g.draw(menuShape);

        int mx = menuX + 24;
        int my = menuY + 38;
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 17));
        g.drawString("DroidLink — Connected: Motorola G82 5G", mx, my);
        g.setColor(new Color(0x34D399));
        g.setFont(new Font("SansSerif", Font.PLAIN, 15));
        g.drawString("🔋 Phone battery: 82%, charging", mx, my + 28);
        g.setColor(new Color(0x94A3B8));
        g.drawString("Link: USB Tunnel · 7 ms RTT", mx, my + 54);
        g.drawString("Mirroring: Auto → Best (USB) · 60 fps", mx, my + 80);

        int curY = my + 102;
        curY = drawMenuDivider(g, menuX, menuW, curY);
        curY = drawMenuRow(g, menuX, menuW, curY, "Open DroidLink Dashboard…", "⌘D", true, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Mirroring Active…", "⌘M", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Stop Screen Mirroring", "", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Send Files to Android…", "", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Browse Android Files (/sdcard)…", "⌘F", false, false);

        curY = drawMenuDivider(g, menuX, menuW, curY);
        curY = drawMenuRow(g, menuX, menuW, curY, "Universal Clipboard Sync", "", false, true);
        curY = drawMenuRow(g, menuX, menuW, curY, "Push Mac Clipboard Now", "", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Android Notification Sync", "", false, true);
        curY = drawMenuRow(g, menuX, menuW, curY, "Recent Notifications (2)", "▸", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Receive with Quick Share", "", false, true);
        g.setColor(new Color(0x94A3B8));
        g.setFont(new Font("SansSerif", Font.PLAIN, 13));
        g.drawString("📥 Quick Share active as “Alex’s MacBook Pro”", mx + 22, curY + 18);
        curY += 30;

        curY = drawMenuDivider(g, menuX, menuW, curY);
        curY = drawMenuRow(g, menuX, menuW, curY, "Take Android Screenshot", "⌘S", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Record Android Screen", "⌘R", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Connection & Pairing", "▸", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Mirroring Settings", "▸", false, false);
        curY = drawMenuRow(g, menuX, menuW, curY, "Launch at Login", "", false, true);

        curY = drawMenuDivider(g, menuX, menuW, curY);
        curY = drawMenuRow(g, menuX, menuW, curY, "Quit DroidLink", "⌘Q", false, false);

        g.dispose();
        ImageIO.write(img, "png", target);
    }

    private static int drawMenuDivider(Graphics2D g, int menuX, int menuW, int y) {
        g.setColor(new Color(255, 255, 255, 26));
        g.drawLine(menuX + 16, y + 6, menuX + menuW - 16, y + 6);
        return y + 16;
    }

    private static int drawMenuRow(Graphics2D g, int menuX, int menuW, int y, String label, String shortcut, boolean highlighted, boolean checked) {
        if (highlighted) {
            g.setColor(new Color(0x2563EB));
            g.fill(new RoundRectangle2D.Float(menuX + 10, y, menuW - 20, 34, 9, 9));
        }
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 15));
        if (checked) {
            g.setColor(new Color(0x34D399));
            g.drawString("✓", menuX + 20, y + 23);
        }
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", highlighted ? Font.BOLD : Font.PLAIN, 16));
        g.drawString(label, menuX + 44, y + 23);
        if (!shortcut.isEmpty()) {
            g.setColor(highlighted ? Color.WHITE : new Color(0x94A3B8));
            g.setFont(new Font("SansSerif", Font.PLAIN, 15));
            g.drawString(shortcut, menuX + menuW - 56, y + 23);
        }
        return y + 36;
    }

    // =========================================================================
    // 2. Android 13+ Motorola G82 5G Jetpack Compose Material 3 Preview (2 Screens)
    // =========================================================================
    private static void renderAndroidPreview(File target) throws Exception {
        int W = 2040, H = 1420;
        BufferedImage img = new BufferedImage(W, H, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = img.createGraphics();
        setupQuality(g);

        // Clean Studio Presentation Backdrop
        g.setPaint(new LinearGradientPaint(0, 0, W, H,
                new float[]{0f, 1f}, new Color[]{new Color(0x070B12), new Color(0x0F1C2E)}));
        g.fillRect(0, 0, W, H);

        // Title Banner at top
        g.setColor(new Color(0x34D399));
        g.setFont(new Font("SansSerif", Font.BOLD, 16));
        g.drawString("DROIDLINK ANDROID 13+ COMPANION  ·  JETPACK COMPOSE + MATERIAL 3  ·  MOTOROLA G82 5G", 90, 56);

        // Render Phone #1 (Left): Ecosystem + Connected Mac Hero + Nearby Discovery + Active Transfers
        drawAndroidPhoneFrame(g, 90, 92, 560, 1240, 1);

        // Render Phone #2 (Center): QR Pairing Scanner Sheet (`QrScannerSheet.kt`)
        drawAndroidPhoneFrame(g, 740, 92, 560, 1240, 2);

        // Render Phone #3 (Right): Sync & Permissions + Recent Transfers (`SyncAndPermissionsTab`)
        drawAndroidPhoneFrame(g, 1390, 92, 560, 1240, 3);

        g.dispose();
        ImageIO.write(img, "png", target);
    }

    private static void drawAndroidPhoneFrame(Graphics2D g, int px, int py, int pw, int ph, int variant) {
        drawShadow(g, px, py, pw, ph, 64, 12, 0.7f);

        // Outer chassis
        g.setColor(new Color(0x1E293B));
        g.fill(new RoundRectangle2D.Float(px, py, pw, ph, 64, 64));
        g.setColor(new Color(0x475569));
        g.setStroke(new BasicStroke(2.5f));
        g.draw(new RoundRectangle2D.Float(px + 1, py + 1, pw - 2, ph - 2, 64, 64));
        g.setStroke(new BasicStroke(1f));

        // Inner OLED screen (`#090D16` from Theme.kt `DroidLinkDarkColors.background`)
        int sx = px + 16, sy = py + 16, sw = pw - 32, sh = ph - 32;
        Shape screenShape = new RoundRectangle2D.Float(sx, sy, sw, sh, 50, 50);
        g.setColor(new Color(0x090D16));
        g.fill(screenShape);

        Graphics2D sg = (Graphics2D) g.create();
        sg.setClip(screenShape);

        // Android 13 Status Bar + Motorola G82 Punch-hole Camera
        sg.setColor(new Color(0xE2E8F0));
        sg.setFont(new Font("SansSerif", Font.BOLD, 15));
        sg.drawString("1:35", sx + 32, sy + 36);
        sg.drawString("5G   Wi-Fi   82%", sx + sw - 155, sy + 36);
        sg.setColor(Color.BLACK);
        sg.fillOval(sx + sw / 2 - 11, sy + 18, 22, 22);

        // Material 3 TopAppBar
        int topY = sy + 56;
        sg.setColor(new Color(0x34D399));
        sg.setFont(new Font("SansSerif", Font.BOLD, 12));
        sg.drawString("DROIDLINK", sx + 26, topY + 22);
        sg.setColor(Color.WHITE);
        sg.setFont(new Font("SansSerif", Font.BOLD, 22));
        sg.drawString("Continuity Ecosystem", sx + 26, topY + 48);
        // QR Scanner icon button top-right
        sg.setColor(new Color(0x1E293B));
        sg.fill(new RoundRectangle2D.Float(sx + sw - 64, topY + 14, 40, 40, 12, 12));
        sg.setColor(new Color(0x34D399));
        sg.drawRect(sx + sw - 52, topY + 26, 16, 16);

        int cy = topY + 72;
        int cw = sw - 44;
        int cx = sx + 22;

        if (variant == 1) {
            // --- SCREEN 1: Ecosystem Tab (Connected MacBook Pro + Quick Actions + Transfers) ---
            int heroH = 238;
            sg.setPaint(new LinearGradientPaint(cx, cy, cx + cw, cy + heroH,
                    new float[]{0f, 1f}, new Color[]{new Color(0x065F46), new Color(0x1D4ED8)}));
            sg.fill(new RoundRectangle2D.Float(cx, cy, cw, heroH, 28, 28));

            sg.setColor(new Color(0x34D399));
            sg.fillOval(cx + 22, cy + 24, 12, 12);
            sg.setColor(new Color(255, 255, 255, 225));
            sg.setFont(new Font("SansSerif", Font.BOLD, 13));
            sg.drawString("CONNECTED VIA USB HIGH-SPEED", cx + 42, cy + 35);

            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 28));
            sg.drawString("Alex’s MacBook Pro", cx + 22, cy + 82);

            sg.setColor(new Color(255, 255, 255, 210));
            sg.setFont(new Font("SansSerif", Font.PLAIN, 15));
            sg.drawString("Mutual TLS Pinned · 7 ms RTT · Battery 82% ⚡", cx + 22, cy + 116);
            sg.drawString("Mac16,1 (Apple M4) · Auto-Failover Wi-Fi Ready", cx + 22, cy + 142);

            // Disconnect outlined button
            sg.setColor(new Color(255, 255, 255, 35));
            sg.fill(new RoundRectangle2D.Float(cx + 22, cy + 168, 148, 44, 22, 22));
            sg.setColor(Color.WHITE);
            sg.draw(new RoundRectangle2D.Float(cx + 22, cy + 168, 148, 44, 22, 22));
            sg.setFont(new Font("SansSerif", Font.BOLD, 15));
            sg.drawString("Disconnect", cx + 52, cy + 196);

            cy += heroH + 26;
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 17));
            sg.drawString("Quick Continuity Actions", cx, cy);
            cy += 16;

            int qw = (cw - 16) / 2;
            drawAndroidActionCard(sg, cx, cy, qw, 124, "Send Files", "AirDrop TLS to Mac", new Color(0x34D399));
            drawAndroidActionCard(sg, cx + qw + 16, cy, qw, 124, "Sync Clipboard", "Push copied item", new Color(0x60A5FA));

            cy += 152;
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 17));
            sg.drawString("Active & Recent Transfers", cx, cy);
            cy += 16;

            drawAndroidTransferCard(sg, cx, cy, cw, "↑ To Alex’s MacBook Pro", "IMG_20261129_MotoG82.jpg, Architecture_Spec.pdf", "384 KB", 1.0f, true);
            cy += 136;
            drawAndroidTransferCard(sg, cx, cy, cw, "↓ From Alex’s MacBook Pro", "Slide_Deck_Final.pdf", "4.8 MB / 6.0 MB", 0.8f, false);

            cy += 152;
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 17));
            sg.drawString("Nearby Macs on Bonjour (_droidlink._tcp)", cx, cy);
            cy += 16;
            sg.setColor(new Color(0x111827));
            sg.fill(new RoundRectangle2D.Float(cx, cy, cw, 86, 20, 20));
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 17));
            sg.drawString("Alex’s MacBook Pro", cx + 22, cy + 36);
            sg.setColor(new Color(0x94A3B8));
            sg.setFont(new Font("SansSerif", Font.PLAIN, 14));
            sg.drawString("192.168.1.42:47921 · Mac16,1 · Pinned ✓", cx + 22, cy + 62);
            sg.setColor(new Color(0x064E3B));
            sg.fill(new RoundRectangle2D.Float(cx + cw - 122, cy + 23, 102, 40, 20, 20));
            sg.setColor(new Color(0x34D399));
            sg.setFont(new Font("SansSerif", Font.BOLD, 14));
            sg.drawString("Active", cx + cw - 94, cy + 48);

        } else if (variant == 2) {
            // --- SCREEN 2: Live CameraX + ZXing QR Pairing ModalBottomSheet ---
            sg.setColor(new Color(0x111827));
            sg.fill(new RoundRectangle2D.Float(cx, cy, cw, 160, 24, 24));
            sg.setColor(new Color(0x94A3B8));
            sg.setFont(new Font("SansSerif", Font.BOLD, 15));
            sg.drawString("READY TO PAIR OR RECONNECT", cx + 22, cy + 42);
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 22));
            sg.drawString("Your Android. Your Mac.", cx + 22, cy + 80);

            // Dim scrim + ModalBottomSheet (`QrScannerSheet.kt`)
            sg.setColor(new Color(0, 0, 0, 145));
            sg.fillRect(sx, sy + 56, sw, sh - 140);

            int sheetY = sy + 240;
            int sheetH = sh - 320;
            sg.setColor(new Color(0x111827));
            sg.fill(new RoundRectangle2D.Float(sx, sheetY, sw, sheetH, 36, 36));
            // Drag handle
            sg.setColor(new Color(0x475569));
            sg.fill(new RoundRectangle2D.Float(sx + sw / 2f - 24, sheetY + 14, 48, 5, 3, 3));

            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 23));
            sg.drawString("Scan Mac Pairing QR Code", cx, sheetY + 62);
            sg.setColor(new Color(0x94A3B8));
            sg.setFont(new Font("SansSerif", Font.PLAIN, 15));
            sg.drawString("Open DroidLink on Mac → Pair Android Device →", cx, sheetY + 92);
            sg.drawString("point your Motorola G82 camera at the QR code.", cx, sheetY + 114);

            // CameraX Viewfinder Box
            int camY = sheetY + 138, camH = 360;
            sg.setColor(new Color(0x05080F));
            sg.fill(new RoundRectangle2D.Float(cx, camY, cw, camH, 24, 24));

            // Stylized QR matrix inside viewfinder
            int qrSize = 180;
            int qx = cx + (cw - qrSize) / 2;
            int qy = camY + (camH - qrSize) / 2;
            sg.setColor(Color.WHITE);
            sg.fill(new RoundRectangle2D.Float(qx - 14, qy - 14, qrSize + 28, qrSize + 28, 16, 16));
            sg.setColor(new Color(0x0F172A));
            for (int r = 0; r < 9; r++) {
                for (int c = 0; c < 9; c++) {
                    boolean finder = (r < 3 && c < 3) || (r < 3 && c >= 6) || (r >= 6 && c < 3);
                    if (finder || ((r * 7 + c * 13) % 3 == 0)) {
                        sg.fillRect(qx + c * 20, qy + r * 20, 16, 16);
                    }
                }
            }
            // Emerald target corner brackets
            sg.setColor(new Color(0x34D399));
            sg.setStroke(new BasicStroke(4f));
            sg.draw(new RoundRectangle2D.Float(qx - 28, qy - 28, qrSize + 56, qrSize + 56, 22, 22));
            sg.setStroke(new BasicStroke(1f));

            // Manual fallback URI input
            int manY = camY + camH + 34;
            sg.setColor(new Color(0xCBD5E1));
            sg.setFont(new Font("SansSerif", Font.BOLD, 14));
            sg.drawString("Or paste pairing URI manually:", cx, manY);

            sg.setColor(new Color(0x1E293B));
            sg.fill(new RoundRectangle2D.Float(cx, manY + 16, cw - 108, 52, 14, 14));
            sg.setColor(new Color(0x94A3B8));
            sg.setFont(new Font("Monospaced", Font.PLAIN, 14));
            sg.drawString("droidlink://pair?v=1&id=mac...", cx + 16, manY + 47);

            sg.setColor(new Color(0x34D399));
            sg.fill(new RoundRectangle2D.Float(cx + cw - 94, manY + 16, 94, 52, 14, 14));
            sg.setColor(new Color(0x022C22));
            sg.setFont(new Font("SansSerif", Font.BOLD, 16));
            sg.drawString("Pair", cx + cw - 64, manY + 48);

        } else {
            // --- SCREEN 3: Sync & Permissions Tab (`SyncAndPermissionsTab`) ---
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 18));
            sg.drawString("Android 13+ Permissions", cx, cy + 16);
            cy += 32;

            String[][] perms = {
                    {"Notification Mirroring & Replies", "Notification Listener enabled"},
                    {"Foreground Service Status Banner", "Persistent link & 1-tap Clipboard"},
                    {"Incoming Call Alerts & Answer", "Caller ContactsContract active"},
                    {"SMS Alerts & Inline Mac Replies", "Granted (SMS_RECEIVED + SEND_SMS)"}
            };
            for (String[] p : perms) {
                sg.setColor(new Color(0x111827));
                sg.fill(new RoundRectangle2D.Float(cx, cy, cw, 78, 18, 18));
                sg.setColor(new Color(0x34D399));
                sg.fillOval(cx + 18, cy + 27, 24, 24);
                sg.setColor(new Color(0x022C22));
                sg.setFont(new Font("SansSerif", Font.BOLD, 14));
                sg.drawString("✓", cx + 25, cy + 44);

                sg.setColor(Color.WHITE);
                sg.setFont(new Font("SansSerif", Font.BOLD, 16));
                sg.drawString(p[0], cx + 56, cy + 34);
                sg.setColor(new Color(0x94A3B8));
                sg.setFont(new Font("SansSerif", Font.PLAIN, 13));
                sg.drawString(p[1], cx + 56, cy + 56);
                cy += 90;
            }

            cy += 12;
            sg.setColor(Color.WHITE);
            sg.setFont(new Font("SansSerif", Font.BOLD, 18));
            sg.drawString("Continuity Modules", cx, cy + 14);
            cy += 28;

            String[] toggles = {
                    "Auto-Reconnect to Trusted Mac",
                    "Universal Clipboard Sync",
                    "Image Clipboard Sync (PNG)",
                    "Notification Sync",
                    "Battery & Thermal Sync",
                    "Incoming Call & SMS Sync"
            };
            sg.setColor(new Color(0x111827));
            sg.fill(new RoundRectangle2D.Float(cx, cy, cw, toggles.length * 56 + 18, 20, 20));
            for (int i = 0; i < toggles.length; i++) {
                int ty = cy + 16 + i * 56;
                sg.setColor(new Color(0xE2E8F0));
                sg.setFont(new Font("SansSerif", Font.PLAIN, 16));
                sg.drawString(toggles[i], cx + 20, ty + 28);
                // Material 3 Switch ON
                sg.setColor(new Color(0x34D399));
                sg.fill(new RoundRectangle2D.Float(cx + cw - 72, ty + 8, 52, 30, 15, 15));
                sg.setColor(new Color(0x022C22));
                sg.fillOval(cx + cw - 46, ty + 11, 24, 24);
            }
        }

        // Material 3 Bottom `NavigationBar`
        int navH = 88;
        int navY = sy + sh - navH;
        sg.setColor(new Color(0x111827));
        sg.fillRect(sx, navY, sw, navH);
        sg.setColor(new Color(255, 255, 255, 18));
        sg.drawLine(sx, navY, sx + sw, navY);

        String[] tabs = {"Ecosystem", "AirDrop", "Sync & Perms", "Macs"};
        int activeIdx = (variant == 3) ? 2 : 0;
        int tabW = sw / 4;
        for (int i = 0; i < 4; i++) {
            int tx = sx + i * tabW;
            if (i == activeIdx) {
                sg.setColor(new Color(0x064E3B));
                sg.fill(new RoundRectangle2D.Float(tx + tabW / 2f - 32, navY + 12, 64, 32, 16, 16));
            }
            sg.setColor(i == activeIdx ? new Color(0x34D399) : new Color(0x94A3B8));
            sg.fillOval(tx + tabW / 2 - 8, navY + 20, 16, 16);
            sg.setFont(new Font("SansSerif", i == activeIdx ? Font.BOLD : Font.PLAIN, 13));
            FontMetrics fm = sg.getFontMetrics();
            int tw = fm.stringWidth(tabs[i]);
            sg.drawString(tabs[i], tx + (tabW - tw) / 2, navY + 64);
        }

        // Gesture pill
        sg.setColor(new Color(255, 255, 255, 90));
        sg.fill(new RoundRectangle2D.Float(sx + sw / 2f - 54, sy + sh - 12, 108, 4, 2, 2));

        sg.dispose();
    }

    private static void drawAndroidActionCard(Graphics2D g, int x, int y, int w, int h, String title, String sub, Color accent) {
        g.setColor(new Color(0x111827));
        g.fill(new RoundRectangle2D.Float(x, y, w, h, 20, 20));
        g.setColor(new Color(accent.getRed(), accent.getGreen(), accent.getBlue(), 45));
        g.fill(new RoundRectangle2D.Float(x + 18, y + 16, 40, 40, 12, 12));
        g.setColor(accent);
        g.fillOval(x + 30, y + 28, 16, 16);
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 17));
        g.drawString(title, x + 18, y + 82);
        g.setColor(new Color(0x94A3B8));
        g.setFont(new Font("SansSerif", Font.PLAIN, 13));
        g.drawString(sub, x + 18, y + 104);
    }

    private static void drawAndroidTransferCard(Graphics2D g, int x, int y, int w, String header, String files, String size, float progress, boolean done) {
        g.setColor(new Color(0x111827));
        g.fill(new RoundRectangle2D.Float(x, y, w, 122, 20, 20));
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 15));
        g.drawString(header, x + 18, y + 32);
        g.setColor(new Color(0x94A3B8));
        g.setFont(new Font("SansSerif", Font.PLAIN, 13));
        g.drawString(size, x + w - 120, y + 32);
        g.drawString(files, x + 18, y + 56);

        if (done) {
            g.setColor(new Color(0x34D399));
            g.setFont(new Font("SansSerif", Font.BOLD, 14));
            g.drawString("✓ SHA-256 Integrity Verified", x + 18, y + 96);
        } else {
            g.setColor(new Color(0x1E293B));
            g.fill(new RoundRectangle2D.Float(x + 18, y + 74, w - 110, 10, 5, 5));
            g.setColor(new Color(0x60A5FA));
            g.fill(new RoundRectangle2D.Float(x + 18, y + 74, (w - 110) * progress, 10, 5, 5));
            g.setColor(new Color(0xF87171));
            g.setFont(new Font("SansSerif", Font.BOLD, 13));
            g.drawString("Cancel", x + w - 74, y + 84);
        }
    }
}
