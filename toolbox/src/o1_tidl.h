/*
 * o1_tidl.h - run a TIDL-compiled network on the C7x/MMA of the T3 Gemstone O1 through TI's TIDL-RT C API.
 * Used by the o1.TIDL Simulink block. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 *
 * The network must be compiled for the AM67A (edgeai-tidl-tools, same SDK version as the board) and offloaded
 * completely, as one subgraph: the artifacts folder holds subgraph_0_tidl_net.bin and subgraph_0_tidl_io_1.bin.
 * One input and one output tensor.
 */
#ifndef O1_TIDL_H
#define O1_TIDL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* element types, as TIDL-RT numbers them */
#define O1_TIDL_UINT8 0
#define O1_TIDL_INT8 1
#define O1_TIDL_UINT16 2
#define O1_TIDL_INT16 3
#define O1_TIDL_FLOAT32 6

/* Loads the network from `artifacts_dir` and creates a TIDL-RT instance.
 *   in_type, out_type   element types (O1_TIDL_*) of the input and output buffers the caller passes
 *   in_n, in_c, in_h, in_w  input shape (NCHW); out_count  number of output elements
 *   core                C7x core to use (1 or 2 on the AM67A; 0 = let TIDL-RT choose)
 * Returns a handle (>= 0) or a negative error code. */
int32_t o1_tidl_open(const char *artifacts_dir, int32_t in_type, int32_t in_n, int32_t in_c, int32_t in_h,
                     int32_t in_w, int32_t out_type, int32_t out_count, int32_t core);

/* Runs the network once: `in` holds the input in NCHW order, `out` receives out_count elements.
 * Returns 0 or a negative error code. */
int32_t o1_tidl_run(int32_t handle, const void *in, void *out);

/* Time of the last o1_tidl_run in milliseconds (wall clock on the Arm, including copies). */
double o1_tidl_last_ms(int32_t handle);

void o1_tidl_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
