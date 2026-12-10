/*
 * o1_mqtt.h - MQTT 3.1.1 client for the O1 Simulink blocks o1.MQTTPublish and o1.MQTTSubscribe.
 *
 * Written from the OASIS MQTT Version 3.1.1 specification (29 October 2014); section numbers in o1_mqtt.c refer to
 * it. No library needed: plain POSIX sockets and one network thread per broker connection, so the same code runs on
 * the board (Linux) and in host test builds on macOS. Other systems get stubs that return O1_MQTT_NO_DRIVER.
 *
 * Real-time rule: o1_mqtt_publish and o1_mqtt_receive never touch the network. They lock the connection's mutex
 * (priority inheritance; the network thread holds it only to copy one message), copy at most one message, and
 * o1_mqtt_publish makes at most one non-blocking write(2) of one byte to a pipe to wake the network thread.
 * The open and close functions may take longer (thread start, at most about 3 s to flush and disconnect).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_MQTT_H
#define O1_MQTT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Status codes: returned by o1_mqtt_publish and o1_mqtt_receive and output by the blocks. The open functions return
 * a handle >= 0 or O1_MQTT_BAD_SETTINGS / O1_MQTT_NO_DRIVER. */
#define O1_MQTT_OK 1            /* connected; Publish: message queued; Subscribe: subscription acknowledged */
#define O1_MQTT_CONNECTING 0    /* no answer from the broker yet; Subscribe: connected, waiting for SUBACK */
#define O1_MQTT_NO_DRIVER (-1)  /* no MQTT driver in this build (not Linux or macOS) */
#define O1_MQTT_BAD_SETTINGS (-2) /* open failed: invalid or conflicting settings or too many blocks (see stderr) */
#define O1_MQTT_UNREACHABLE (-3) /* broker not reachable: name not resolved, TCP connect failed or no CONNACK */
#define O1_MQTT_LOST (-4)       /* connection lost: closed, network error or no answer to PINGREQ */
#define O1_MQTT_REFUSED (-5)    /* broker refused the connection (CONNACK return code on stderr) */
#define O1_MQTT_SUB_REFUSED (-6) /* broker refused the subscription (SUBACK 0x80) */
#define O1_MQTT_QUEUE_FULL (-7) /* Publish: O1_MQTT_QUEUE messages already wait; this one was dropped */

#define O1_MQTT_MAX_PAYLOAD 65536u /* bytes per message the blocks send or keep */
#define O1_MQTT_MAX_TOPIC 1024u    /* bytes in a topic name or filter */
#define O1_MQTT_QUEUE 32u          /* messages per Publish block waiting for the network or for PUBACK */

/* Opens a publisher: messages of exactly nbytes (1..O1_MQTT_MAX_PAYLOAD) on topic (no wildcards), qos 0 or 1,
 * retain 0 or 1. Blocks with the same host, port and client_id share one connection; their keepalive_s, username
 * and password must then be the same. host: name or IPv4/IPv6 address; client_id "" = "o1<hostname><pid>";
 * keepalive_s 0..65535 (0 = off); username/password "" = none (a password needs a user name, 3.1.2.9).
 * Returns a handle >= 0 or O1_MQTT_BAD_SETTINGS. The connection is made in the background. */
int32_t o1_mqtt_publisher_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                               const char *username, const char *password, const char *topic, int32_t qos,
                               int32_t retain, uint32_t nbytes);

/* Queues one message of nbytes (the size given at open). Returns O1_MQTT_OK when queued; otherwise the message is
 * dropped and the return value says why (O1_MQTT_CONNECTING, _UNREACHABLE, _LOST, _REFUSED: not connected;
 * O1_MQTT_QUEUE_FULL; O1_MQTT_BAD_SETTINGS: bad handle or size). */
int32_t o1_mqtt_publish(int32_t handle, const void *data, uint32_t nbytes);

/* Messages of this publisher dropped so far: offered while not connected or with a full queue, or QoS 0 messages
 * still queued when the connection was lost. */
uint32_t o1_mqtt_dropped(int32_t handle);

/* Opens a subscriber to filter (wildcards + and # allowed, 4.7.1), qos 0 or 1, keeping nbytes
 * (1..O1_MQTT_MAX_PAYLOAD) of the newest message. Connection settings as for o1_mqtt_publisher_open. */
int32_t o1_mqtt_subscriber_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                                const char *username, const char *password, const char *filter, int32_t qos,
                                uint32_t nbytes);

/* If messages arrived since the previous call: copies the newest one into data (nbytes, the size given at open;
 * truncated, or zero-padded after its end) and sets *length to its full payload size in bytes. Otherwise data and
 * *length are left as they are. *count = messages arrived since the previous call. Returns the status: O1_MQTT_OK
 * when subscribed, else O1_MQTT_CONNECTING, _UNREACHABLE, _LOST, _REFUSED, _SUB_REFUSED or _BAD_SETTINGS. */
int32_t o1_mqtt_receive(int32_t handle, void *data, uint32_t nbytes, int32_t *length, int32_t *count);

/* Close a block. The last block of a connection sends the messages still queued and waits for the PUBACKs of QoS 1
 * messages (at most 1 s), sends DISCONNECT and ends the network thread. */
void o1_mqtt_publisher_close(int32_t handle);
void o1_mqtt_subscriber_close(int32_t handle);

/* 1 when s is a valid topic name (is_filter 0) or topic filter (is_filter 1) for these blocks: 1..O1_MQTT_MAX_TOPIC
 * printable ASCII characters; a name has no wildcards; in a filter "#" is last and alone in its level and "+" fills
 * its level (4.7.1). Otherwise 0. */
int32_t o1_mqtt_topic_valid(const char *s, int32_t is_filter);

/* 1 when topic name topic matches topic filter filter (4.7.1, 4.7.2: a filter that starts with a wildcard does not
 * match a name that starts with '$'), otherwise 0. */
int32_t o1_mqtt_topic_matches(const char *filter, const char *topic);

#ifdef __cplusplus
}
#endif

#endif
