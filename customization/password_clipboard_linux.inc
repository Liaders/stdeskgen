#include <cstring>
// This runs on GTK's platform thread. GTK owns the selection and serializes
// callbacks. The secret stays in the clipboard until the next user copy.
static void rdgen_secret_get(GtkClipboard*, GtkSelectionData* selection, guint info, gpointer owner) {
  const gchar* secret = static_cast<const gchar*>(owner);
  if (info == 1) {
    const guchar marker = 1;
    gtk_selection_data_set(selection, gtk_selection_data_get_target(selection), 8, &marker, 1);
  } else {
    gtk_selection_data_set_text(selection, secret, -1);
  }
}
static void rdgen_secret_clear(GtkClipboard*, gpointer owner) {
  gchar* secret = static_cast<gchar*>(owner);
  if (secret) { volatile gchar* p = secret; for (gsize n = strlen(secret); n > 0; --n) *p++ = 0; }
  g_free(secret);
}
static void rdgen_secret_init(FlView* view) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "statusdesk/secret-clipboard", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel,
    [](FlMethodChannel*, FlMethodCall* call, gpointer) {
      FlValue* args = fl_method_call_get_args(call);
      bool success = false;
      if (strcmp(fl_method_call_get_name(call), "copy") == 0 &&
          args && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
        gchar* secret = g_strdup(fl_value_get_string(args));
        GtkTargetEntry targets[] = {
          {const_cast<gchar*>("UTF8_STRING"), 0, 0},
          {const_cast<gchar*>("text/plain;charset=utf-8"), 0, 0},
          {const_cast<gchar*>("StatusDesk.SecretClipboard.v1"), 0, 1}
        };
        GtkClipboard* clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
        success = gtk_clipboard_set_with_data(clipboard, targets, 3,
            rdgen_secret_get, rdgen_secret_clear, secret);
        if (!success) rdgen_secret_clear(clipboard, secret);
      }
      g_autoptr(FlValue) result = fl_value_new_bool(success);
      g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
      fl_method_call_respond(call, response, nullptr);
    }, nullptr, nullptr);
  g_object_set_data_full(G_OBJECT(view), "rdgen-secret-channel", channel, g_object_unref);
}
