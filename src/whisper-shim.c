/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The one call Marquee makes of whisper.cpp, in C because its parameters are a large struct passed by value */

#include "whisper-shim.h"

#include <ggml-backend.h>
#include <whisper.h>

/* What was said is nobody's business: whisper.cpp logs nothing */
static void
silence (enum ggml_log_level level, const char *text, void *data)
{
}

static bool
cancelled (void *cancellable)
{
    return g_cancellable_is_cancelled (cancellable);
}

char *
marquee_whisper_transcribe (const char *model, const float *samples, int n_samples, const char *language,
                            GCancellable *cancellable)
{
    static gsize loaded = 0;
    if (g_once_init_enter (&loaded)) {
        whisper_log_set (silence, NULL);
        /* The builds of the CPU backend for different processors, where it was built that way */
        ggml_backend_load_all ();
        g_once_init_leave (&loaded, 1);
    }

    struct whisper_context_params context_params = whisper_context_default_params ();
    context_params.use_gpu = false;
    struct whisper_context *context = whisper_init_from_file_with_params (model, context_params);
    if (context == NULL) {
        return NULL;
    }

    struct whisper_full_params params = whisper_full_default_params (WHISPER_SAMPLING_GREEDY);
    params.n_threads = CLAMP ((int) g_get_num_processors () / 2, 1, 8);
    params.language = whisper_is_multilingual (context) && whisper_lang_id (language) >= 0 ? language : "auto";
    params.no_context = true;
    params.no_timestamps = true;
    params.suppress_nst = true;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_special = false;
    params.print_timestamps = false;
    params.abort_callback = cancelled;
    params.abort_callback_user_data = cancellable;

    GString *text = NULL;
    if (!g_cancellable_is_cancelled (cancellable)
        && whisper_full (context, params, samples, n_samples) == 0
        && !g_cancellable_is_cancelled (cancellable)) {
        text = g_string_new (NULL);
        for (int i = 0; i < whisper_full_n_segments (context); i++) {
            g_string_append (text, whisper_full_get_segment_text (context, i));
        }
    }
    whisper_free (context);
    return text != NULL ? g_string_free (text, FALSE) : NULL;
}
