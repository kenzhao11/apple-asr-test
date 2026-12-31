package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test

class E2ERegressionTest {
    @Test fun silenceTextRecognizesOnlySilenceMarkers() {
        for (text in listOf("/sil", " /sil  ", "/SIL。", "/sil /sil", "", "。。")) {
            assertTrue(text, isSilenceText(text))
        }
        assertTrue(isSilenceText("。/sil，"))
        for (text in listOf("你好", "Silence is golden.", "sil 是什么", "Spend your life in your own way.")) {
            assertFalse(text, isSilenceText(text))
        }
    }

    @Test fun e2eEndUsesWallClockAndReportsFallback() {
        assertEquals(111.752, e2eEnd(100.0, 11.752, 11.440).first, 1e-9)
        assertFalse(e2eEnd(100.0, 11.752, 11.440).second)
        assertEquals(111.440, e2eEnd(100.0, null, 11.440).first, 1e-9)
        assertTrue(e2eEnd(100.0, null, 11.440).second)
    }

    @Test fun segmentFeaturesUseFrameP95AndPeak() {
        val features = segmentFeatures(FloatArray(320) { 0.5f } + FloatArray(320))
        assertEquals("0.500", diagnosticNumber(features.peak))
        assertEquals("-6.021", diagnosticNumber(features.p95Db))
    }

    @Test fun csvHeaderAppendsDiagnosticsAfterOriginalColumns() {
        val original = "id,wav,mic_mode,silence_ms,lang,asr_text,tr_text,seg_audio_s,queue_wait_s,asr_s,tr_first_s,tr_full_s,tts_start_s,e2e_text_s,e2e_first_char_s,e2e_voice_s,mem_mb,error,wall_end_s,audio_clock_s"
        assertEquals("$original,seg_peak,seg_p95_db,noise_floor_db", E2E_HEADER)
    }
}
