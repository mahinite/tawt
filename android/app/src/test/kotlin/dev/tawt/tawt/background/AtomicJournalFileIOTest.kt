package dev.tawt.tawt.background

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Pure-JVM implementation of [AtomicFileOps] with failure-injection hooks so
 * tests run cleanly on real temporary directories without Android framework stubs.
 */
internal class FakeAtomicFileOps : AtomicFileOps {
  var failEnsureDir: IOException? = null
  var failRead: IOException? = null
  var failWriteTemp: IOException? = null
  var failRename: IOException? = null
  var failSyncDir: IOException? = null

  private val writeTempCounter = AtomicInteger(0)
  private val renameCounter = AtomicInteger(0)
  private val syncDirCounter = AtomicInteger(0)
  val writeTempCalls: Int get() = writeTempCounter.get()
  val renameCalls: Int get() = renameCounter.get()
  val syncDirCalls: Int get() = syncDirCounter.get()
  val observedTempNames: MutableList<String> = mutableListOf()

  override fun ensureDirectory(dir: File) {
    failEnsureDir?.let { throw it }
    ensureDirectoryCommon(dir)
  }

  override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? {
    failRead?.let { throw it }
    return readBytesBoundedCommon(file, maxBytes)
  }

  override fun fileSizeBytes(file: File): Long {
    return fileSizeBytesCommon(file)
  }

  override fun writeTempAndSync(tempFile: File, bytes: ByteArray) {
    writeTempCounter.incrementAndGet()
    synchronized(observedTempNames) {
      observedTempNames.add(tempFile.name)
    }
    failWriteTemp?.let { throw it }
    writeTempAndSyncCommon(tempFile, bytes)
  }

  override fun atomicRename(source: File, target: File) {
    renameCounter.incrementAndGet()
    failRename?.let { throw it }
    if (target.exists() && !target.delete()) {
      throw IOException("Failed to remove existing target file: ${target.name}")
    }
    if (!source.renameTo(target)) {
      throw IOException("Failed to rename ${source.name} -> ${target.name}")
    }
  }

  override fun syncDirectory(dir: File) {
    syncDirCounter.incrementAndGet()
    failSyncDir?.let { throw it }
  }

  override fun deleteQuietly(file: File) {
    deleteQuietlyCommon(file)
  }
}

class AtomicJournalFileIOTest {
  @get:Rule
  val tempFolder = TemporaryFolder()

  private fun newJournalDir(): File = File(tempFolder.root, JournalConstants.STORAGE_DIR_NAME)

  @Test
  fun readsNullWhenDirectoryOrFileIsMissingWithoutCreatingDirectory() {
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = FakeAtomicFileOps())

    assertNull(io.readBytes())
    assertEquals(0L, io.fileSizeBytes())
    assertTrue(!dir.exists())
  }

  @Test
  fun writesAtomicallySyncsDirectoryAndReadsBackExactBytes() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val payload = """{"hello":"world"}""".toByteArray(StandardCharsets.UTF_8)

    io.writeAtomic(payload)

    assertEquals(1, ops.writeTempCalls)
    assertEquals(1, ops.renameCalls)
    assertEquals(1, ops.syncDirCalls)
    assertTrue(io.targetFile.exists())
    assertArrayEquals(payload, io.readBytes())
    assertEquals(payload.size.toLong(), io.fileSizeBytes())
    assertTrue(io.listOrphanedTempFiles().isEmpty())
  }

  @Test
  fun failureBeforeRenamePreservesPreviousSnapshotAndDeletesTempFile() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val original = "original-snapshot".toByteArray(StandardCharsets.UTF_8)
    io.writeAtomic(original)

    ops.failWriteTemp = IOException("Simulated ENOSPC during temp write")
    try {
      io.writeAtomic("replacement-snapshot".toByteArray(StandardCharsets.UTF_8))
      fail("Expected IOException")
    } catch (_: IOException) {
      // Expected
    }

    assertArrayEquals(original, io.readBytes())
    assertTrue("Temp file should be cleaned up", io.listOrphanedTempFiles().isEmpty())
    assertEquals(1, ops.renameCalls)
  }

  @Test
  fun renameFailurePreservesPreviousSnapshotAndDeletesTempFile() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val original = "committed-v1".toByteArray(StandardCharsets.UTF_8)
    io.writeAtomic(original)

    ops.failRename = IOException("Simulated rename failure")
    try {
      io.writeAtomic("uncommitted-v2".toByteArray(StandardCharsets.UTF_8))
      fail("Expected IOException")
    } catch (_: IOException) {
      // Expected
    }

    assertArrayEquals(original, io.readBytes())
    assertTrue("Temp file should be cleaned up after failed rename", io.listOrphanedTempFiles().isEmpty())
  }

  @Test
  fun syncDirectoryFailureAfterRenamePropagatesErrorWithoutDeletingTarget() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val next = "committed-v2".toByteArray(StandardCharsets.UTF_8)

    ops.failSyncDir = IOException("Simulated EIO on dir fsync")
    try {
      io.writeAtomic(next)
      fail("Expected IOException")
    } catch (_: IOException) {
      // Expected
    }

    assertTrue(io.targetFile.exists())
    assertArrayEquals(next, io.readBytes())
    assertTrue(io.listOrphanedTempFiles().isEmpty())
  }

  @Test
  fun orphanedTempFilesAreNeverPromotedOnRead() {
    val dir = newJournalDir()
    dir.mkdirs()
    val orphan = File(dir, "${JournalConstants.JOURNAL_FILE_NAME}.tmp.99.deadbeef")
    orphan.writeText("""{"should":"never-load"}""", StandardCharsets.UTF_8)

    val io = AtomicJournalFileIO(dir, fileOps = FakeAtomicFileOps())
    assertNull(io.readBytes())
    assertEquals(listOf(orphan), io.listOrphanedTempFiles())
  }

  @Test
  fun rejectsOversizedWriteBeforeTouchingDisk() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val oversized = ByteArray(JournalConstants.MAX_SERIALIZED_BYTES + 1) { 'x'.code.toByte() }

    try {
      io.writeAtomic(oversized)
      fail("Expected NativeJournalException(JOURNAL_FULL)")
    } catch (e: NativeJournalException) {
      assertEquals(JournalErrorCode.JOURNAL_FULL, e.errorCode)
    }

    assertEquals(0, ops.writeTempCalls)
    assertEquals(0, ops.renameCalls)
    assertTrue(!dir.exists())
  }

  @Test
  fun readBytesIsBoundedAgainstOversizedCorruptFiles() {
    val dir = newJournalDir()
    dir.mkdirs()
    val hugeFile = File(dir, JournalConstants.JOURNAL_FILE_NAME)
    val actualLength = JournalConstants.MAX_SERIALIZED_BYTES + 1024
    hugeFile.writeBytes(ByteArray(actualLength) { 'a'.code.toByte() })

    val io = AtomicJournalFileIO(dir, fileOps = FakeAtomicFileOps())
    val read = io.readBytes()
    assertNotNull(read)
    assertEquals(JournalConstants.MAX_SERIALIZED_BYTES + 1, read!!.size)
    assertEquals(actualLength.toLong(), io.fileSizeBytes())
  }

  @Test
  fun generatesUniqueTempFileNamesConcurrently() {
    val ops = FakeAtomicFileOps()
    val dir = newJournalDir()
    val pool = Executors.newFixedThreadPool(4)
    val seen = ConcurrentHashMap.newKeySet<String>()
    val count = 40

    try {
      val futures = (1..count).map { i ->
        pool.submit {
          val tempIo = AtomicJournalFileIO(
            directory = File(dir, "worker-$i"),
            fileOps = ops,
          )
          tempIo.writeAtomic("payload-$i".toByteArray(StandardCharsets.UTF_8))
          seen.add("worker-$i")
        }
      }
      futures.forEach { it.get(5, TimeUnit.SECONDS) }
    } finally {
      pool.shutdownNow()
    }

    assertEquals(count, seen.size)
    assertEquals(count, ops.observedTempNames.toSet().size)
  }
}
