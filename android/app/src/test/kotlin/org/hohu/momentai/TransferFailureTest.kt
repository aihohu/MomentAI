package org.hohu.momentai

import io.flutter.plugin.common.MethodChannel
import java.io.EOFException
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.CancellationException
import org.junit.Assert.assertEquals
import org.junit.Test

class TransferFailureTest {
    @Test fun sendsNoExceptionMessageOrDetailsToFlutter() {
        var response: Triple<String, String?, Any?>? = null
        val result = object : MethodChannel.Result {
            override fun success(value: Any?) = error("Expected an error response")
            override fun notImplemented() = error("Expected a transfer response")
            override fun error(code: String, message: String?, details: Any?) {
                response = Triple(code, message, details)
            }
        }
        result.reportTransferFailure(FileNotFoundException("personal-recording.momentai"))
        assertEquals(Triple("transfer_unavailable", null, null), response)
    }

    @Test fun reportsOnlyStableCodesForProviderAndRuntimeErrors() {
        val detail = "unavailable private-recording.momentai"
        assertEquals("transfer_unavailable", FileNotFoundException(detail).transferCode())
        assertEquals("transfer_unavailable", SecurityException(detail).transferCode())
        assertEquals("transfer_cancelled", CancellationException(detail).transferCode())
        assertEquals("transfer_failed", IOException(detail).transferCode())
        assertEquals("transfer_failed", IllegalStateException("transfer_space").transferCode())
    }

    @Test fun distinguishesCorruptInputFromUnrelatedFailures() {
        val badField = IllegalArgumentException("Invalid field: private-note")
        assertEquals("transfer_invalid", badField.asArchiveReadFailure().transferCode())
        assertEquals("transfer_invalid", EOFException().asArchiveReadFailure().transferCode())
        assertEquals("transfer_failed", badField.transferCode())
        val lowStorage = TransferFailure(TransferIssue.SPACE)
        assertEquals("transfer_space", lowStorage.asArchiveReadFailure().transferCode())
    }

    @Test fun preservesAudioImportRecoveryCodes() {
        for (code in listOf("audioInvalidTitle", "audioCancelled", "audioUnsupported", "audioExpired", "audioSpace")) {
            assertEquals(code, AudioImportException(code).transferCode())
        }
    }
}
