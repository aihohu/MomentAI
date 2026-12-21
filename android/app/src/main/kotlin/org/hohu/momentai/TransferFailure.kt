package org.hohu.momentai

import android.content.ActivityNotFoundException
import android.database.sqlite.SQLiteFullException
import android.os.OperationCanceledException
import android.system.ErrnoException
import android.system.OsConstants
import java.io.EOFException
import java.io.FileNotFoundException
import java.nio.charset.CharacterCodingException
import java.util.concurrent.CancellationException
import org.json.JSONException

internal enum class TransferIssue(val code: String) {
    AUDIO_BOUNDARY("transfer_audio_boundary"),
    BUSY("transfer_busy"),
    CANCELLED("transfer_cancelled"),
    SPACE("transfer_space"),
    INVALID("transfer_invalid"),
    UNSUPPORTED("transfer_unsupported"),
    TOO_LARGE("transfer_too_large"),
    EXPIRED("transfer_expired"),
    CONFLICT("transfer_conflict"),
    UNAVAILABLE("transfer_unavailable"),
    FAILED("transfer_failed")
}

internal class TransferFailure(val issue: TransferIssue, cause: Throwable? = null) : Exception(issue.code, cause)

// Only classify validation failures as corrupt input while reading a selected archive.
// The same exception types during export can indicate an unrelated application failure.
internal fun Exception.asArchiveReadFailure(): Exception = when (this) {
    is IllegalArgumentException, is JSONException, is NoSuchElementException,
    is EOFException, is CharacterCodingException -> TransferFailure(TransferIssue.INVALID, this)
    else -> this
}

internal fun Throwable.transferCode(): String = when {
    this is AudioImportException -> kind
    this is TransferFailure -> issue.code
    this is CancellationException || this is OperationCanceledException -> TransferIssue.CANCELLED.code
    this is SQLiteFullException || (this as? ErrnoException ?: cause as? ErrnoException)?.errno == OsConstants.ENOSPC ->
        TransferIssue.SPACE.code
    this is SecurityException || this is ActivityNotFoundException || this is FileNotFoundException ->
        TransferIssue.UNAVAILABLE.code
    else -> TransferIssue.FAILED.code
}
