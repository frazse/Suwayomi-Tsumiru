#ifndef TSUMIRU_LINUX_GAMEPAD_H_
#define TSUMIRU_LINUX_GAMEPAD_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

void register_gamepad(GtkWindow* window, FlBinaryMessenger* messenger);

#endif
