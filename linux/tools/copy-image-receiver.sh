#!/usr/bin/env bash
set -euo pipefail

if [[ $# < 1 || $# > 2 || ( $# == 2 && $2 != opaque ) ]]; then
    echo "usage: copy-image-receiver.sh OUTPUT.png [opaque]" >&2
    exit 2
fi
opaque=${2:-}

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
cat > "$tmpdir/receiver.c" <<'C'
#include <gtk/gtk.h>

static GMainLoop *loop;
static const char *output;
static int opaque;
static int status = 1;

static void read_texture(GObject *clipboard, GAsyncResult *result, gpointer unused)
{
    (void)unused;
    g_autoptr(GError) error = NULL;
    g_autoptr(GdkTexture) texture =
        gdk_clipboard_read_texture_finish(GDK_CLIPBOARD(clipboard), result, &error);
    if (!texture) {
        g_printerr("clipboard read failed: %s\n", error ? error->message : "no image");
        g_main_loop_quit(loop);
        return;
    }

    if (gdk_texture_get_width(texture) != 30 || gdk_texture_get_height(texture) != 18) {
        g_printerr("expected 30x18 image, got %ux%u\n",
                   gdk_texture_get_width(texture), gdk_texture_get_height(texture));
        g_main_loop_quit(loop);
        return;
    }

    GdkTextureDownloader *downloader = gdk_texture_downloader_new(texture);
    gdk_texture_downloader_set_format(downloader, GDK_MEMORY_R8G8B8A8);
    gsize stride = 0;
    g_autoptr(GBytes) pixels = gdk_texture_downloader_download_bytes(downloader, &stride);
    gdk_texture_downloader_free(downloader);
    const guint8 *rgba = g_bytes_get_data(pixels, NULL);
    g_autoptr(GBytes) png = gdk_texture_save_to_png_bytes(texture);
    guint8 corner_alpha = rgba[17 * stride + 3];
    if (rgba[0] == 0x24 && rgba[1] == 0x5e && rgba[2] == 0xf0 && rgba[3] == 255 &&
        corner_alpha == (opaque ? 255 : 0) &&
        g_file_set_contents(output, g_bytes_get_data(png, NULL), g_bytes_get_size(png), &error)) {
        g_print("separate GTK receiver confirmed 30x18 RGB and %s alpha\n",
                opaque ? "opaque" : "transparent");
        status = 0;
    } else {
        g_printerr("clipboard pixels or output mismatch: %s\n",
                   error ? error->message : "wrong pixel");
    }
    g_main_loop_quit(loop);
}

static gboolean start_read(gpointer clipboard)
{
    gdk_clipboard_read_texture_async(GDK_CLIPBOARD(clipboard), NULL, read_texture, NULL);
    return G_SOURCE_REMOVE;
}

static gboolean timed_out(gpointer unused)
{
    (void)unused;
    g_printerr("clipboard read timed out\n");
    g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

int main(int argc, char **argv)
{
    if (argc < 2 || argc > 3) return 2;
    output = argv[1];
    opaque = argc == 3 && g_str_equal(argv[2], "opaque");
    gtk_init();
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return 2;
    loop = g_main_loop_new(NULL, FALSE);
    GtkWidget *window = gtk_window_new();
    gtk_window_set_title(GTK_WINDOW(window), "Family Connect clipboard receiver");
    gtk_window_set_default_size(GTK_WINDOW(window), 360, 180);
    gtk_window_present(GTK_WINDOW(window));
    g_timeout_add(650, start_read, gdk_display_get_clipboard(display));
    g_timeout_add_seconds(9, timed_out, NULL);
    g_main_loop_run(loop);
    gtk_window_destroy(GTK_WINDOW(window));
    g_main_loop_unref(loop);
    return status;
}
C

"${CC:-cc}" -std=c11 -Wall -Wextra -Werror \
    $(pkg-config --cflags gtk4) "$tmpdir/receiver.c" \
    $(pkg-config --libs gtk4) -o "$tmpdir/receiver"
"$tmpdir/receiver" "$1" ${opaque:+"$opaque"}
