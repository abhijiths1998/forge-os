// "foundry/tiles": the pieces of a document the engines drew, each as a
// texture Flutter composes. Dart owns their lifetime.
//   update {key, width, height, pixels} -> the texture's id
//   drop   {key}
#include "tiles.h"

#include <cstring>
#include <map>
#include <vector>

struct _ForgeTile {
  FlPixelBufferTexture parent_instance;
  GMutex lock;
  // The raster thread reads `shown` while the next picture is put in `next`.
  std::vector<uint8_t>* next;
  std::vector<uint8_t>* shown;
  uint32_t width, height, shown_width, shown_height;
  gboolean fresh;
};

G_DECLARE_FINAL_TYPE(ForgeTile, forge_tile, FORGE, TILE, FlPixelBufferTexture)
G_DEFINE_TYPE(ForgeTile, forge_tile, fl_pixel_buffer_texture_get_type())

static gboolean forge_tile_copy(FlPixelBufferTexture* texture,
                                const uint8_t** buffer, uint32_t* width,
                                uint32_t* height, GError** error) {
  ForgeTile* self = FORGE_TILE(texture);
  g_mutex_lock(&self->lock);
  if (self->fresh) {
    self->shown->swap(*self->next);
    self->shown_width = self->width;
    self->shown_height = self->height;
    self->fresh = FALSE;
  }
  *buffer = self->shown->data();
  *width = self->shown_width;
  *height = self->shown_height;
  g_mutex_unlock(&self->lock);
  return TRUE;
}

static void forge_tile_finalize(GObject* object) {
  ForgeTile* self = FORGE_TILE(object);
  delete self->next;
  delete self->shown;
  g_mutex_clear(&self->lock);
  G_OBJECT_CLASS(forge_tile_parent_class)->finalize(object);
}

static void forge_tile_class_init(ForgeTileClass* klass) {
  G_OBJECT_CLASS(klass)->finalize = forge_tile_finalize;
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = forge_tile_copy;
}

static void forge_tile_init(ForgeTile* self) {
  g_mutex_init(&self->lock);
  self->next = new std::vector<uint8_t>();
  self->shown = new std::vector<uint8_t>();
}

static FlTextureRegistrar* registrar = nullptr;
static std::map<int64_t, ForgeTile*> tiles;

static int64_t int_arg(FlValue* map, const char* name) {
  FlValue* v = fl_value_lookup_string(map, name);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(v)
             : 0;
}

static void tiles_cb(FlMethodChannel* channel, FlMethodCall* call,
                     gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  int64_t key = int_arg(args, "key");
  if (strcmp(method, "update") == 0) {
    int64_t width = int_arg(args, "width"), height = int_arg(args, "height");
    FlValue* pixels = fl_value_lookup_string(args, "pixels");
    if (pixels != nullptr &&
        fl_value_get_type(pixels) == FL_VALUE_TYPE_UINT8_LIST && width > 0 &&
        height > 0 && width <= 4096 && height <= 4096 &&
        fl_value_get_length(pixels) == static_cast<size_t>(width * height * 4)) {
      ForgeTile* tile = tiles[key];
      if (tile == nullptr) {
        tile = FORGE_TILE(g_object_new(forge_tile_get_type(), nullptr));
        fl_texture_registrar_register_texture(registrar, FL_TEXTURE(tile));
        tiles[key] = tile;
      }
      const uint8_t* data = fl_value_get_uint8_list(pixels);
      g_mutex_lock(&tile->lock);
      tile->next->assign(data, data + width * height * 4);
      tile->width = width;
      tile->height = height;
      tile->fresh = TRUE;
      g_mutex_unlock(&tile->lock);
      fl_texture_registrar_mark_texture_frame_available(registrar,
                                                        FL_TEXTURE(tile));
      g_autoptr(FlValue) id =
          fl_value_new_int(fl_texture_get_id(FL_TEXTURE(tile)));
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(id));
    } else {
      response = FL_METHOD_RESPONSE(
          fl_method_error_response_new("tile", "bad tile", nullptr));
    }
  } else if (strcmp(method, "drop") == 0) {
    auto found = tiles.find(key);
    if (found != tiles.end()) {
      fl_texture_registrar_unregister_texture(registrar,
                                              FL_TEXTURE(found->second));
      g_object_unref(found->second);
      tiles.erase(found);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

void forge_tiles_channel(FlView* view) {
  FlEngine* engine = fl_view_get_engine(view);
  registrar = fl_engine_get_texture_registrar(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "foundry/tiles",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, tiles_cb, nullptr,
                                            nullptr);
}
