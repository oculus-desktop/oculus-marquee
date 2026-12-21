/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

#pragma once

#include <gio/gio.h>

/* The words in @samples (mono, 16 kHz) as the model at @model hears them, or NULL if it can't be run or
 * @cancellable is cancelled. Blocks, so call it from a thread of its own. */
char *marquee_whisper_transcribe (const char *model, const float *samples, int n_samples, const char *language,
                                  GCancellable *cancellable);
