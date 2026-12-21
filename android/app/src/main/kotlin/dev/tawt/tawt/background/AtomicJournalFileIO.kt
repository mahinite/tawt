package dev.tawt.tawt.background

import android.content.Context
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

/**
 * Injectable low-level file operations backing [AtomicJournalFileIO].
 *
 * Isolates POSIX/Android syscalls so JVM unit tests can exercise real temp
 * directories while deterministically injecting write, sync, or rename
 * failures without mocking Android framework statics.
 */
interface AtomicFileOps {
  @Throws(IOException::class)
  fun ensureDirectory(dir: File)

  /**
   * Reads up to [maxBytes] from [file], returning `null` if [file] does not
   * exist. Throws [IOException] if [file] is not a regular file or cannot be
   * read.
   */
  @Throws(IOException::class)
  fun readBytesBounded(file: File, maxBytes: Int): ByteArray?

  /** Returns the byte length of [file], or `0L` if it does not exist. */
  @Throws(IOException::class)
  fun fileSizeBytes(file: File): Long

  /** Writes all [bytes] to [tempFile], flushes streams, and calls `fd.sync()`. */
  @Throws(IOException::class)
  fun writeTempAndSync(tempFile: File, bytes: ByteArray)

  /** Atomically replaces [target] with [source] within the same directory. */
  @Throws(IOException::class)
  fun atomicRename(source: File, target: File)

  /** Performs best-effort fsync of [dir] after an atomic rename. */
  @Throws(IOException::class)
  fun syncDirectory(dir: File)

  /** Deletes [file] if present without throwing. */
  fun deleteQuietly(file: File)
}

/**
 * Android implementation of [AtomicFileOps] using API 21+ POSIX syscalls
 * (`Os.rename`, `Os.open`, `Os.fsync`, `Os.close`) and `FileDescriptor.sync()`
 * so minimum SDK compatibility is preserved without `java.nio.file.Files.move`.
 */
class AndroidAtomicFileOps : AtomicFileOps {
  override fun ensureDirectory(dir: File) {
    ensureDirectoryCommon(dir)
  }

  override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? {
    return readBytesBoundedCommon(file, maxBytes)
  }

  override fun fileSizeBytes(file: File): Long {
    return fileSizeBytesCommon(file)
  }

  override fun writeTempAndSync(tempFile: File, bytes: ByteArray) {
    writeTempAndSyncCommon(tempFile, bytes)
  }

  override fun atomicRename(source: File, target: File) {
    try {
      Os.rename(source.absolutePath, target.absolutePath)
    } catch (e: ErrnoException) {
      throw IOException(
        "Atomic rename failed (${source.name} -> ${target.name}): ${e.message}",
        e,
      )
    }
  }

  override fun syncDirectory(dir: File) {
    var fd: FileDescriptor? = null
    try {
      fd = Os.open(dir.absolutePath, OsConstants.O_RDONLY, 0)
      Os.fsync(fd)
    } catch (e: ErrnoException) {
      // Some filesystems do not support fsync on directory descriptors; ignore
      // only those documented non-fatal errno values and surface I/O failures.
      if (e.errno == OsConstants.EINVAL ||
        e.errno == OsConstants.EBADF ||
        e.errno == OsConstants.EROFS
      ) {
        return
      }
      throw IOException("Failed to fsync journal directory '${dir.name}': ${e.message}", e)
    } finally {
      if (fd != null) {
        try {
          Os.close(fd)
        } catch (_: ErrnoException) {
          // Ignore close errors after fsync attempt.
        }
      }
    }
  }

  override fun deleteQuietly(file: File) {
    deleteQuietlyCommon(file)
  }
}

/**
 * Crash-safe single-file journal storage under app-private internal storage:
 * `context.noBackupFilesDir/tawt_bg/event_journal.v1.json`.
 *
 * Guarantees:
 * - Writes strictly to a unique temp file in the same directory.
 * - Flushes and calls `fd.sync()` before atomic rename.
 * - Never overwrites the committed journal prior to sync completion.
 * - Never promotes orphaned `*.tmp.*` files automatically.
 * - Cleans up temp files best-effort if an error occurs before rename.
 */
class AtomicJournalFileIO(
  val directory: File,
  val fileName: String = JournalConstants.JOURNAL_FILE_NAME,
  private val fileOps: AtomicFileOps = AndroidAtomicFileOps(),
) {
  val targetFile: File = File(directory, fileName)
  private val tempCounter = AtomicLong(0L)

  /**
   * Reads the committed journal bytes (capped at `MAX_SERIALIZED_BYTES + 1` so
   * oversized corrupt files cannot cause unbounded memory allocation).
   *
   * Returns `null` when the directory or active journal file does not exist.
   * Orphaned temporary files are ignored and never promoted.
   */
  @Throws(IOException::class)
  fun readBytes(): ByteArray? {
    if (!directory.exists()) {
      return null
    }
    if (!directory.isDirectory) {
      throw IOException("Journal storage path is not a directory: ${directory.absolutePath}")
    }
    return fileOps.readBytesBounded(targetFile, JournalConstants.MAX_SERIALIZED_BYTES + 1)
  }

  /** Returns the byte length of the active journal file, or `0L` if absent. */
  @Throws(IOException::class)
  fun fileSizeBytes(): Long {
    if (!directory.exists()) {
      return 0L
    }
    if (!directory.isDirectory) {
      throw IOException("Journal storage path is not a directory: ${directory.absolutePath}")
    }
    return fileOps.fileSizeBytes(targetFile)
  }

  /**
   * Atomically writes [bytes] to [targetFile] via temp file → `fd.sync()` →
   * atomic rename → best-effort parent directory `fsync`.
   */
  @Throws(IOException::class)
  fun writeAtomic(bytes: ByteArray) {
    if (bytes.size > JournalConstants.MAX_SERIALIZED_BYTES) {
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_FULL,
        "Payload size (${bytes.size} bytes) exceeds MAX_SERIALIZED_BYTES (${JournalConstants.MAX_SERIALIZED_BYTES})",
        health = JournalHealth.FULL,
      )
    }

    fileOps.ensureDirectory(directory)
    val tempFile = createTempFileHandle()
    var renamed = false
    try {
      fileOps.writeTempAndSync(tempFile, bytes)
      fileOps.atomicRename(tempFile, targetFile)
      renamed = true
      fileOps.syncDirectory(directory)
    } finally {
      if (!renamed) {
        fileOps.deleteQuietly(tempFile)
      }
    }
  }

  /** Lists any orphaned temporary files left in [directory] by prior crashes. */
  fun listOrphanedTempFiles(): List<File> {
    if (!directory.exists() || !directory.isDirectory) {
      return emptyList()
    }
    val prefix = "$fileName.tmp."
    return directory.listFiles { _, name -> name.startsWith(prefix) }?.toList() ?: emptyList()
  }

  private fun createTempFileHandle(): File {
    val seq = tempCounter.incrementAndGet()
    val nonce = UUID.randomUUID().toString().substring(0, 8)
    return File(directory, "$fileName.tmp.$seq.$nonce")
  }

  companion object {
    fun forAndroid(context: Context): AtomicJournalFileIO {
      val dir = File(context.noBackupFilesDir, JournalConstants.STORAGE_DIR_NAME)
      return AtomicJournalFileIO(
        directory = dir,
        fileName = JournalConstants.JOURNAL_FILE_NAME,
        fileOps = AndroidAtomicFileOps(),
      )
    }
  }
}

internal fun ensureDirectoryCommon(dir: File) {
  if (dir.exists()) {
    if (!dir.isDirectory) {
      throw IOException("Journal directory path exists and is not a directory: ${dir.absolutePath}")
    }
    return
  }
  if (!dir.mkdirs() && !dir.isDirectory) {
    throw IOException("Failed to create journal directory: ${dir.absolutePath}")
  }
}

internal fun readBytesBoundedCommon(file: File, maxBytes: Int): ByteArray? {
  if (!file.exists()) {
    return null
  }
  if (!file.isFile) {
    throw IOException("Journal path is not a regular file: ${file.absolutePath}")
  }
  FileInputStream(file).use { input ->
    val buffer = ByteArray(maxBytes)
    var totalRead = 0
    while (totalRead < maxBytes) {
      val read = input.read(buffer, totalRead, maxBytes - totalRead)
      if (read == -1) {
        break
      }
      totalRead += read
    }
    return if (totalRead == buffer.size) buffer else buffer.copyOf(totalRead)
  }
}

internal fun fileSizeBytesCommon(file: File): Long {
  if (!file.exists()) {
    return 0L
  }
  if (!file.isFile) {
    throw IOException("Journal path is not a regular file: ${file.absolutePath}")
  }
  return file.length()
}

internal fun writeTempAndSyncCommon(tempFile: File, bytes: ByteArray) {
  FileOutputStream(tempFile, false).use { output ->
    output.write(bytes)
    output.flush()
    output.fd.sync()
  }
}

internal fun deleteQuietlyCommon(file: File) {
  try {
    if (file.exists()) {
      file.delete()
    }
  } catch (_: Throwable) {
    // Best-effort cleanup only.
  }
}
