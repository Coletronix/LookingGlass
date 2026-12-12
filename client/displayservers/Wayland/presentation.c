/**
 * Looking Glass
 * Copyright © 2017-2026 The Looking Glass Authors
 * https://looking-glass.io
 *
 * This program is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation; either version 2 of the License, or (at your option)
 * any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
 * more details.
 *
 * You should have received a copy of the GNU General Public License along
 * with this program; if not, write to the Free Software Foundation, Inc., 59
 * Temple Place, Suite 330, Boston, MA 02111-1307 USA
 */

#define _GNU_SOURCE
#include "wayland.h"

#include <stdbool.h>
#include <string.h>
#include <errno.h>

#include <wayland-client.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdatomic.h>

#include "common/debug.h"
#include "common/time.h"

struct FrameData
{
  struct timespec sent;
  uint64_t serial;
};

/* winboat-local: received-frame serial maintained by the frame thread
 * (main.c); LG_PRESENT_LOG=<file> logs one line per presentation feedback
 * ("P <msc> <serial> <present_us>" or "D <serial>") for judder analysis */
extern _Atomic uint64_t g_lgFrameSerial;
/* anti-judder support (main.c): judder events seen while the guest streams at
 * ~display rate, and the display refresh period reported by the compositor */
extern _Atomic uint64_t g_lgJudderEvents;
extern _Atomic uint64_t g_lgRefreshNs;
extern _Atomic uint64_t g_lgLastPresentNs;

static void judderDetect(uint64_t presentNs, uint64_t serial, uint32_t refreshNs)
{
  static uint64_t prevNs = 0, prevSerial = 0;
  static uint64_t winNs = 0, winSerial = 0;
  static bool     active = false;

  if (refreshNs)
    atomic_store_explicit(&g_lgRefreshNs, refreshNs, memory_order_relaxed);
  const uint64_t R = refreshNs ? refreshNs :
    atomic_load_explicit(&g_lgRefreshNs, memory_order_relaxed);
  if (!R)
    return;

  /* streaming = the guest delivered >= 80% of display rate over the last 1s */
  if (!winNs || presentNs - winNs >= 1000000000ULL)
  {
    if (winNs)
    {
      const double expected = (double)(presentNs - winNs) / (double)R;
      active = (double)(serial - winSerial) >= 0.8 * expected;
    }
    winNs = presentNs;
    winSerial = serial;
  }

  if (prevNs && presentNs > prevNs)
  {
    const uint64_t dm = (presentNs - prevNs + R / 2) / R;   /* vblanks elapsed */
    const uint64_t ds = serial - prevSerial;                 /* guest frames shown */
    if (active && dm >= 1 && dm <= 4 && ds != dm)
      atomic_fetch_add_explicit(&g_lgJudderEvents, 1, memory_order_relaxed);
  }
  if (presentNs >= prevNs)
  {
    atomic_store_explicit(&g_lgLastPresentNs, presentNs, memory_order_relaxed);
    prevNs = presentNs;
    prevSerial = serial;
  }
}
static FILE * presentLog = NULL;
static bool   presentLogInit = false;

static FILE * presentLogFile(void)
{
  if (!presentLogInit)
  {
    presentLogInit = true;
    const char * path = getenv("LG_PRESENT_LOG");
    if (path && *path)
    {
      presentLog = fopen(path, "w");
      if (presentLog)
        setvbuf(presentLog, NULL, _IOLBF, 0);
    }
  }
  return presentLog;
}

static void presentationClockId(void * data,
    struct wp_presentation * presentation, uint32_t clkId)
{
  wlWm.clkId = clkId;
}

static const struct wp_presentation_listener presentationListener = {
  .clock_id = presentationClockId,
};

static void presentationFeedbackSyncOutput(void * data,
    struct wp_presentation_feedback * feedback, struct wl_output * output)
{
  // Do nothing.
}

static void presentationFeedbackPresented(void * opaque,
    struct wp_presentation_feedback * feedback, uint32_t tvSecHi, uint32_t tvSecLo,
    uint32_t tvNsec, uint32_t refresh, uint32_t seqHi, uint32_t seqLo, uint32_t flags)
{
  struct FrameData * data = opaque;
  struct timespec present = {
    .tv_sec = (uint64_t) tvSecHi << 32 | tvSecLo,
    .tv_nsec = tvNsec,
  };
  struct timespec delta;

  tsDiff(&delta, &present, &data->sent);
  ringbuffer_push(wlWm.photonTimings, &(float){ delta.tv_sec + delta.tv_nsec * 1e-6f });
  judderDetect(present.tv_sec * 1000000000ULL + present.tv_nsec, data->serial, refresh);
  FILE * pl = presentLogFile();
  if (pl)
    fprintf(pl, "P %llu %llu %llu\n",
        (unsigned long long)((uint64_t)seqHi << 32 | seqLo),
        (unsigned long long)data->serial,
        (unsigned long long)(present.tv_sec * 1000000ULL + present.tv_nsec / 1000));
  free(data);
  wp_presentation_feedback_destroy(feedback);
}

static void presentationFeedbackDiscarded(void * data,
    struct wp_presentation_feedback * feedback)
{
  FILE * pl = presentLogFile();
  if (pl)
    fprintf(pl, "D %llu\n",
        (unsigned long long)((struct FrameData *)data)->serial);
  free(data);
  wp_presentation_feedback_destroy(feedback);
}

static const struct wp_presentation_feedback_listener presentationFeedbackListener = {
  .sync_output = presentationFeedbackSyncOutput,
  .presented = presentationFeedbackPresented,
  .discarded = presentationFeedbackDiscarded,
};

bool waylandPresentationInit(void)
{
  if (wlWm.presentation)
  {
    wlWm.photonTimings = ringbuffer_new(256, sizeof(float));
    wlWm.photonGraph   = app_registerGraph("PHOTON", wlWm.photonTimings,
        0.0f, 30.0f, NULL);
    wp_presentation_add_listener(wlWm.presentation, &presentationListener, NULL);
  }
  return true;
}

void waylandPresentationFree(void)
{
  if (!wlWm.presentation)
    return;

  wp_presentation_destroy(wlWm.presentation);
  app_unregisterGraph(wlWm.photonGraph);
  ringbuffer_free(&wlWm.photonTimings);
}

void waylandPresentationFrame(void)
{
  if (!wlWm.presentation)
    return;

  struct FrameData * data = malloc(sizeof(*data));
  if (!data)
  {
    DEBUG_ERROR("out of memory");
    return;
  }

  data->serial = atomic_load_explicit(&g_lgFrameSerial, memory_order_relaxed);
  if (clock_gettime(wlWm.clkId, &data->sent))
  {
    DEBUG_ERROR("clock_gettime failed: %s\n", strerror(errno));
    free(data);
    return;
  }

  struct wp_presentation_feedback * feedback = wp_presentation_feedback(wlWm.presentation, wlWm.surface);
  wp_presentation_feedback_add_listener(feedback, &presentationFeedbackListener, data);
}
