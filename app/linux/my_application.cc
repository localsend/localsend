#include "my_application.h"

#include <cstddef>
#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"

#include <errno.h>
#include <fcntl.h>
#include <glib/gstdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  bool is_wayland;
  // Directory holding the software rendering files, see get_state_dir().
  gchar* state_dir;
  // Path of kRenderCheckFile.
  gchar* render_check_path;
  // Locked file descriptor of the render check while this launch owns it.
  int render_check_fd;
  // In-flight org.freedesktop.portal.Background requests.
  GList* portal_requests;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Software rendering (https://github.com/localsend/localsend/issues/3233).
//
// The Flutter engine reads FLUTTER_LINUX_RENDERER when it is created, so the
// renderer has to be chosen here, before the FlView exists.
// - kSoftwareRenderingFile: exists while software rendering is enabled.
//   Written by the settings toggle and by the crash fallback below.
// - kRenderCheckFile: written before an OpenGL launch and deleted shortly
//   after the first frame or when the app quits on purpose (exitApp() in
//   exit_helper.dart). If it still exists on the next launch,
//   the previous one died before it could render (e.g. "No provider of
//   glBlitFramebuffer found" aborts the process), so we switch to software
//   rendering. The owning launch holds an flock on it, so a launch that starts
//   while another one is still checking (e.g. a double click on the launcher)
//   can tell a running check from a crashed one.
static const char kSoftwareRenderingFile[] = "software_rendering";
static const char kRenderCheckFile[] = "render_check";
static const guint kRenderCheckSeconds = 3;

// Returns the directory next to the executable in portable mode (settings.json
// next to the executable, see shared_preferences_portable.dart), otherwise the
// app's data directory (~/.local/share/org.localsend.localsend_app).
static gchar* get_state_dir() {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    gchar* exe_dir = g_path_get_dirname(exe);
    g_autofree gchar* portable_settings =
        g_build_filename(exe_dir, "settings.json", nullptr);
    if (g_file_test(portable_settings, G_FILE_TEST_EXISTS)) {
      return exe_dir;
    }
    g_free(exe_dir);
  }
  return g_build_filename(g_get_user_data_dir(), APPLICATION_ID, nullptr);
}

static bool state_file_exists(MyApplication* self, const char* name) {
  g_autofree gchar* path = g_build_filename(self->state_dir, name, nullptr);
  return g_file_test(path, G_FILE_TEST_EXISTS);
}

static bool write_state_file(MyApplication* self, const char* name) {
  g_autoptr(GError) error = nullptr;
  if (g_mkdir_with_parents(self->state_dir, 0700) != 0) {
    g_warning("Failed to create %s", self->state_dir);
    return false;
  }
  g_autofree gchar* path = g_build_filename(self->state_dir, name, nullptr);
  if (!g_file_set_contents(path, "", 0, &error)) {
    g_warning("Failed to write %s: %s", path, error->message);
    return false;
  }
  return true;
}

static bool delete_state_file(MyApplication* self, const char* name) {
  g_autofree gchar* path = g_build_filename(self->state_dir, name, nullptr);
  if (g_unlink(path) != 0 && errno != ENOENT) {
    g_warning("Failed to delete %s: %s", path, g_strerror(errno));
    return false;
  }
  return true;
}

static bool software_rendering_requested() {
  return g_strcmp0(g_getenv("FLUTTER_LINUX_RENDERER"), "software") == 0;
}

// Whether fd is still the file at path (and not deleted or replaced).
static bool fd_matches_path(int fd, const char* path) {
  struct stat fd_stat, path_stat;
  return fstat(fd, &fd_stat) == 0 && stat(path, &path_stat) == 0 &&
         fd_stat.st_dev == path_stat.st_dev &&
         fd_stat.st_ino == path_stat.st_ino;
}

enum class RenderCheck { kNone, kRunning, kCrashed };

// Inspects the render check left by another launch.
static RenderCheck read_render_check(MyApplication* self) {
  int fd = open(self->render_check_path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    return RenderCheck::kNone;
  }
  RenderCheck result;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    // Its launch is still running and holds the lock.
    result = RenderCheck::kRunning;
  } else if (!fd_matches_path(fd, self->render_check_path)) {
    // Its launch passed the check and deleted it in the meantime.
    result = RenderCheck::kNone;
  } else {
    // Nobody holds the lock anymore: its launch died during the check.
    result = RenderCheck::kCrashed;
  }
  close(fd);
  return result;
}

// Deletes the render check if this launch owns it.
static void release_render_check(MyApplication* self) {
  int fd = self->render_check_fd;
  if (fd < 0) {
    return;
  }
  self->render_check_fd = -1;
  if (fd_matches_path(fd, self->render_check_path)) {
    unlink(self->render_check_path);
  }
  close(fd);
}

static bool arm_render_check(MyApplication* self) {
  if (g_mkdir_with_parents(self->state_dir, 0700) != 0) {
    g_warning("Failed to create %s", self->state_dir);
    return false;
  }

  // Lock a temporary file and move it into place, so other launches never see
  // an unlocked check.
  g_autofree gchar* tmp_path =
      g_strdup_printf("%s.%d", self->render_check_path, (int)getpid());
  int fd = open(tmp_path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (fd < 0) {
    g_warning("Failed to write %s: %s", tmp_path, g_strerror(errno));
    return false;
  }
  if (flock(fd, LOCK_EX | LOCK_NB) != 0 ||
      rename(tmp_path, self->render_check_path) != 0) {
    g_warning("Failed to arm %s: %s", self->render_check_path,
              g_strerror(errno));
    close(fd);
    unlink(tmp_path);
    return false;
  }

  self->render_check_fd = fd;
  return true;
}

// Decides the renderer for this launch. Must run before the FlView is created.
// Returns true if the render check was armed.
static bool setup_renderer(MyApplication* self, bool start_hidden) {
  if (software_rendering_requested()) {
    // Set by the user, nothing to decide.
    return false;
  }

  if (state_file_exists(self, kSoftwareRenderingFile)) {
    g_setenv("FLUTTER_LINUX_RENDERER", "software", TRUE);
    return false;
  }

  switch (read_render_check(self)) {
    case RenderCheck::kCrashed:
      g_warning(
          "The previous launch exited before rendering its first frame. "
          "Enabling software rendering, it can be disabled in the settings.");
      write_state_file(self, kSoftwareRenderingFile);
      delete_state_file(self, kRenderCheckFile);
      g_setenv("FLUTTER_LINUX_RENDERER", "software", TRUE);
      return false;
    case RenderCheck::kRunning:
      // Another launch is still checking this renderer. This one most likely
      // hands over to it, and only one check fits into the file anyway.
      return false;
    case RenderCheck::kNone:
      break;
  }

  if (start_hidden) {
    // A hidden window may never render, which would look like a crash.
    return false;
  }

  return arm_render_check(self);
}

static gboolean render_check_passed_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  release_render_check(self);
  g_object_unref(self);
  return G_SOURCE_REMOVE;
}

static void first_frame_cb(MyApplication* self, FlView* view) {
  // The first frame is drawn right after this signal, so give the renderer a
  // moment before declaring it working.
  g_timeout_add_seconds(kRenderCheckSeconds, render_check_passed_cb,
                        g_object_ref(self));
}

// XDG Desktop Portal Background autostart (Flatpak).
//
// Calls org.freedesktop.portal.Background.RequestBackground asynchronously and
// waits for the org.freedesktop.portal.Request.Response signal.
struct BackgroundPortalRequest {
  gint ref_count;
  MyApplication* app;  // non-null while tracked in app->portal_requests
  FlMethodCall* method_call;
  GDBusConnection* connection;
  GCancellable* cancellable;
  gboolean autostart;
  gchar** commandline;
  gchar* handle_token;
  gchar* request_path;
  guint signal_subscription_id;
  bool completed;
};

static BackgroundPortalRequest* background_portal_request_ref(
    BackgroundPortalRequest* req) {
  g_atomic_int_inc(&req->ref_count);
  return req;
}

static void background_portal_request_unref(BackgroundPortalRequest* req) {
  if (req == nullptr) {
    return;
  }
  if (!g_atomic_int_dec_and_test(&req->ref_count)) {
    return;
  }
  g_clear_object(&req->method_call);
  g_clear_object(&req->connection);
  g_clear_object(&req->cancellable);
  g_clear_pointer(&req->commandline, g_strfreev);
  g_clear_pointer(&req->handle_token, g_free);
  g_clear_pointer(&req->request_path, g_free);
  g_free(req);
}

static void background_portal_request_unref_notify(gpointer data) {
  background_portal_request_unref(static_cast<BackgroundPortalRequest*>(data));
}

static void background_portal_request_finish(BackgroundPortalRequest* req,
                                             FlMethodResponse* response) {
  if (req->completed) {
    return;
  }
  req->completed = true;

  if (req->app != nullptr) {
    req->app->portal_requests = g_list_remove(req->app->portal_requests, req);
    req->app = nullptr;
  }

  if (req->signal_subscription_id != 0 && req->connection != nullptr) {
    guint sub_id = req->signal_subscription_id;
    req->signal_subscription_id = 0;
    g_dbus_connection_signal_unsubscribe(req->connection, sub_id);
  }

  if (req->cancellable != nullptr) {
    g_cancellable_cancel(req->cancellable);
  }

  if (response != nullptr && req->method_call != nullptr) {
    fl_method_call_respond(req->method_call, response, nullptr);
  }

  background_portal_request_unref(req);
}

static void background_portal_request_fail(BackgroundPortalRequest* req,
                                           const gchar* code,
                                           const gchar* message) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_error_response_new(code, message, nullptr));
  background_portal_request_finish(req, response);
}

static void on_portal_response_signal(GDBusConnection* connection,
                                      const gchar* sender_name,
                                      const gchar* object_path,
                                      const gchar* interface_name,
                                      const gchar* signal_name,
                                      GVariant* parameters,
                                      gpointer user_data) {
  BackgroundPortalRequest* req =
      static_cast<BackgroundPortalRequest*>(user_data);
  if (req->completed) {
    return;
  }

  if (parameters == nullptr ||
      !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ua{sv})"))) {
    background_portal_request_fail(req, "PORTAL_ERROR",
                                   "Unexpected portal Response signature");
    return;
  }

  guint32 response_code = 2;
  g_autoptr(GVariant) results = nullptr;
  g_variant_get(parameters, "(u@a{sv})", &response_code, &results);

  gboolean autostart = FALSE;
  gboolean background = FALSE;
  g_variant_lookup(results, "autostart", "b", &autostart);
  g_variant_lookup(results, "background", "b", &background);

  g_autoptr(FlValue) result_map = fl_value_new_map();
  fl_value_set_string_take(
      result_map, "response",
      fl_value_new_int(static_cast<int64_t>(response_code)));
  fl_value_set_string_take(result_map, "autostart",
                           fl_value_new_bool(autostart != FALSE));
  fl_value_set_string_take(result_map, "background",
                           fl_value_new_bool(background != FALSE));
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(result_map));
  background_portal_request_finish(req, response);
}

static void subscribe_portal_response(BackgroundPortalRequest* req) {
  if (req->signal_subscription_id != 0) {
    guint old_id = req->signal_subscription_id;
    req->signal_subscription_id = 0;
    g_dbus_connection_signal_unsubscribe(req->connection, old_id);
  }
  req->signal_subscription_id = g_dbus_connection_signal_subscribe(
      req->connection, "org.freedesktop.portal.Desktop",
      "org.freedesktop.portal.Request", "Response", req->request_path, nullptr,
      G_DBUS_SIGNAL_FLAGS_NONE, on_portal_response_signal,
      background_portal_request_ref(req),
      background_portal_request_unref_notify);
}

static void on_request_background_reply(GObject* source,
                                        GAsyncResult* res,
                                        gpointer user_data) {
  BackgroundPortalRequest* req =
      static_cast<BackgroundPortalRequest*>(user_data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), res, &error);

  if (req->completed) {
    background_portal_request_unref(req);
    return;
  }

  if (reply == nullptr) {
    background_portal_request_fail(
        req, "PORTAL_ERROR",
        error != nullptr ? error->message : "RequestBackground failed");
    background_portal_request_unref(req);
    return;
  }

  const gchar* returned_path = nullptr;
  g_variant_get(reply, "(&o)", &returned_path);
  if (returned_path != nullptr &&
      g_strcmp0(returned_path, req->request_path) != 0) {
    g_free(req->request_path);
    req->request_path = g_strdup(returned_path);
    subscribe_portal_response(req);
  }

  background_portal_request_unref(req);
}

static void on_session_bus_ready(GObject* source,
                                 GAsyncResult* res,
                                 gpointer user_data) {
  BackgroundPortalRequest* req =
      static_cast<BackgroundPortalRequest*>(user_data);
  g_autoptr(GError) error = nullptr;
  GDBusConnection* conn = g_bus_get_finish(res, &error);

  if (req->completed) {
    g_clear_object(&conn);
    background_portal_request_unref(req);
    return;
  }

  if (conn == nullptr) {
    background_portal_request_fail(
        req, "PORTAL_ERROR",
        error != nullptr ? error->message : "Failed to connect to session bus");
    background_portal_request_unref(req);
    return;
  }

  req->connection = conn;

  const gchar* unique_name = g_dbus_connection_get_unique_name(conn);
  if (unique_name == nullptr || unique_name[0] == '\0') {
    background_portal_request_fail(req, "PORTAL_ERROR",
                                   "Session bus connection has no unique name");
    background_portal_request_unref(req);
    return;
  }

  static guint64 request_counter = 0;
  req->handle_token = g_strdup_printf("localsend_bg_%d_%" G_GUINT64_FORMAT,
                                      static_cast<int>(getpid()),
                                      ++request_counter);

  g_autofree gchar* sender =
      g_strdup(unique_name[0] == ':' ? unique_name + 1 : unique_name);
  g_strdelimit(sender, ".", '_');
  req->request_path = g_strdup_printf(
      "/org/freedesktop/portal/desktop/request/%s/%s", sender,
      req->handle_token);

  // Subscribe before sending RequestBackground to avoid missing a fast Response.
  subscribe_portal_response(req);

  GVariantBuilder options_builder;
  g_variant_builder_init(&options_builder, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options_builder, "{sv}", "handle_token",
                        g_variant_new_string(req->handle_token));
  g_variant_builder_add(&options_builder, "{sv}", "autostart",
                        g_variant_new_boolean(req->autostart));
  if (req->autostart && req->commandline != nullptr &&
      req->commandline[0] != nullptr) {
    g_variant_builder_add(
        &options_builder, "{sv}", "commandline",
        g_variant_new_strv(
            const_cast<const gchar* const*>(req->commandline), -1));
  }

  GVariant* params = g_variant_new("(sa{sv})", "", &options_builder);
  g_dbus_connection_call(
      conn, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
      "org.freedesktop.portal.Background", "RequestBackground", params,
      G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, -1, req->cancellable,
      on_request_background_reply, background_portal_request_ref(req));

  background_portal_request_unref(req);
}

static void handle_request_background_autostart(MyApplication* self,
                                                FlMethodCall* method_call) {
  FlValue* args = fl_method_call_get_args(method_call);
  if (fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_error_response_new("INVALID_ARGUMENTS",
                                     "Expected a map", nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  FlValue* autostart_value = fl_value_lookup_string(args, "autostart");
  if (autostart_value == nullptr ||
      fl_value_get_type(autostart_value) != FL_VALUE_TYPE_BOOL) {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_error_response_new("INVALID_ARGUMENTS",
                                     "Expected bool 'autostart'", nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  gchar** commandline = nullptr;
  FlValue* cmd_value = fl_value_lookup_string(args, "commandline");
  if (cmd_value != nullptr && fl_value_get_type(cmd_value) != FL_VALUE_TYPE_NULL) {
    if (fl_value_get_type(cmd_value) != FL_VALUE_TYPE_LIST) {
      g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
          fl_method_error_response_new("INVALID_ARGUMENTS",
                                       "Expected string list 'commandline'",
                                       nullptr));
      fl_method_call_respond(method_call, response, nullptr);
      return;
    }
    size_t len = fl_value_get_length(cmd_value);
    if (len > 0) {
      commandline = g_new0(gchar*, len + 1);
      for (size_t i = 0; i < len; i++) {
        FlValue* item = fl_value_get_list_value(cmd_value, i);
        if (fl_value_get_type(item) != FL_VALUE_TYPE_STRING) {
          g_strfreev(commandline);
          g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
              fl_method_error_response_new(
                  "INVALID_ARGUMENTS",
                  "Expected string elements in 'commandline'", nullptr));
          fl_method_call_respond(method_call, response, nullptr);
          return;
        }
        commandline[i] = g_strdup(fl_value_get_string(item));
      }
    }
  }

  BackgroundPortalRequest* req = g_new0(BackgroundPortalRequest, 1);
  req->ref_count = 1;
  req->app = self;
  req->method_call = FL_METHOD_CALL(g_object_ref(method_call));
  req->cancellable = g_cancellable_new();
  req->autostart = fl_value_get_bool(autostart_value) ? TRUE : FALSE;
  req->commandline = commandline;

  self->portal_requests = g_list_prepend(self->portal_requests, req);

  g_bus_get(G_BUS_TYPE_SESSION, req->cancellable, on_session_bus_ready,
            background_portal_request_ref(req));
}

static void platform_method_call_cb(FlMethodChannel* channel,
                                    FlMethodCall* method_call,
                                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "isWayland") == 0) {
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(self->is_wayland)));
  } else if (strcmp(method, "isSoftwareRenderingEnabled") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(state_file_exists(self, kSoftwareRenderingFile))));
  } else if (strcmp(method, "setSoftwareRenderingEnabled") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    if (fl_value_get_type(args) != FL_VALUE_TYPE_BOOL) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "INVALID_ARGUMENTS", "Expected a bool", nullptr));
    } else {
      bool success = fl_value_get_bool(args)
                         ? write_state_file(self, kSoftwareRenderingFile)
                         : delete_state_file(self, kSoftwareRenderingFile);
      response = FL_METHOD_RESPONSE(
          fl_method_success_response_new(fl_value_new_bool(success)));
    }
  } else if (strcmp(method, "releaseRenderCheck") == 0) {
    // Called before quitting on purpose, which is not a rendering crash.
    release_render_check(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "requestBackgroundAutostart") == 0) {
    handle_request_background_autostart(self, method_call);
    return;
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Check if --hidden is present in arguments
  bool start_hidden = false;
  if (self->dart_entrypoint_arguments != nullptr) {
    for (int i = 0; self->dart_entrypoint_arguments[i] != nullptr; i++) {
      if (strcmp(self->dart_entrypoint_arguments[i], "--hidden") == 0) {
        start_hidden = true;
        break;
      }
    }
  }

  // If have GTK_CSD in env and it is equal to 1 then add the gtk header bar
  // to always use client side decorations
  const char* GTK_CSD = getenv("GTK_CSD");
  if (GTK_CSD && strcmp(GTK_CSD, "1") == 0) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "LocalSend");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "LocalSend");
  }

  gtk_window_set_default_size(window, 400, 500);

  if (!start_hidden) {
    gtk_widget_show(GTK_WIDGET(window));
  } else {
    // Realize the window so plugins (like tray) can initialize, 
    // but don't map it to the screen.
    gtk_widget_realize(GTK_WIDGET(window));
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  bool render_check = setup_renderer(self, start_hidden);

  FlView* view = fl_view_new(project);

  if (render_check) {
    g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                             self);
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) platform_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "org.localsend.localsend_app/platform", FL_METHOD_CODEC(codec));
#ifdef GDK_WINDOWING_WAYLAND
  self->is_wayland = GDK_IS_WAYLAND_DISPLAY(
      gtk_widget_get_display(GTK_WIDGET(window)));
#endif
  fl_method_channel_set_method_call_handler(
      platform_channel, platform_method_call_cb, self, nullptr);

  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  if (!start_hidden) {
    gtk_widget_grab_focus(GTK_WIDGET(view));
  }
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  while (self->portal_requests != nullptr) {
    BackgroundPortalRequest* req =
        static_cast<BackgroundPortalRequest*>(self->portal_requests->data);
    background_portal_request_finish(req, nullptr);
  }
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  // Returning from main() is a regular quit.
  release_render_check(self);
  g_clear_pointer(&self->state_dir, g_free);
  g_clear_pointer(&self->render_check_path, g_free);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->state_dir = get_state_dir();
  self->render_check_path =
      g_build_filename(self->state_dir, kRenderCheckFile, nullptr);
  self->render_check_fd = -1;
  self->portal_requests = nullptr;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);
  // Use a readable application name for the system tray.
  g_set_application_name("LocalSend");

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}
