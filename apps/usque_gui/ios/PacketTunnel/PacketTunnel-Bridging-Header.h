#ifndef USQUE_IOS_PACKET_TUNNEL_BRIDGING_HEADER_H
#define USQUE_IOS_PACKET_TUNNEL_BRIDGING_HEADER_H

#include "../../../../crates/usque-macos-runtime/include/usque_macos_runtime.h"

typedef void *UsqueIosRuntimeHandle;

static inline int32_t usque_ios_runtime_send_session_packet(
    UsqueIosRuntimeHandle runtime,
    const uint8_t *packet,
    size_t packet_len,
    const uint8_t *session,
    size_t session_len) {
  return usque_macos_runtime_send_session_packet(
      (UsqueMacosRuntime *)runtime, packet, packet_len, session, session_len);
}

static inline int32_t usque_ios_runtime_receive_packet(
    UsqueIosRuntimeHandle runtime,
    UsqueMacosBuffer *out) {
  return usque_macos_runtime_receive_packet((UsqueMacosRuntime *)runtime, out);
}

static inline void usque_ios_runtime_buffer_free(UsqueMacosBuffer buffer) {
  usque_macos_buffer_free(buffer);
}

static inline int32_t usque_ios_packet_io_link_check(void) {
  UsqueMacosBuffer output = { NULL, 0 };
  int32_t send_status =
      usque_macos_runtime_send_session_packet(NULL, NULL, 0, NULL, 0);
  int32_t receive_status = usque_macos_runtime_receive_packet(NULL, &output);
  return send_status == -1 && receive_status == -1 ? 1 : 0;
}

#endif
