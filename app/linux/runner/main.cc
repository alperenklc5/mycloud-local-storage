#include "my_application.h"

int main(int argc, char** argv) {
  // On some Wayland compositors (seen on COSMIC with hybrid Intel/NVIDIA
  // graphics) the Flutter view spins at ~50% CPU and stops responding.
  // XWayland works reliably, so prefer it; MYCLOUD_WAYLAND=1 opts back in.
  // The session may export GDK_BACKEND=wayland,x11, which overrides
  // gdk_set_allowed_backends(), so set the variable itself.
  if (g_strcmp0(g_getenv("MYCLOUD_WAYLAND"), "1") != 0 &&
      g_getenv("DISPLAY") != nullptr) {
    g_setenv("GDK_BACKEND", "x11", TRUE);
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
