#ifndef TSUMIRU_LINUX_DUAL_SCREEN_H_
#define TSUMIRU_LINUX_DUAL_SCREEN_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

void place_dual_screen_primary(GtkWindow* primary);
void register_dual_screen(GtkWindow* primary, FlBinaryMessenger* messenger);

#endif
