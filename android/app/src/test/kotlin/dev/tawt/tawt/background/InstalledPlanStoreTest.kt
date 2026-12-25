package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files

private class TempPlanFileOps(
  var failWrite: Boolean = false,
  var failRename: Boolean = false,
  var failRead: Boolean = false,
) : AtomicFileOps {
  override fun ensureDirectory(dir: File) {
    ensureDirectoryCommon(dir)
  }

  override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? {
    if (failRead) throw IOException("simulated read error")
    return readBytesBoundedCommon(file, maxBytes)
  }

  override fun fileSizeBytes(file: File): Long = fileSizeBytesCommon(file)

  override fun writeTempAndSync(tempFile: File, bytes: ByteArray) {
    if (failWrite) throw IOException("simulated write error")
    writeTempAndSyncCommon(tempFile, bytes)
  }

  override fun atomicRename(source: File, target: File) {
    if (failRename) throw IOException("simulated rename error")
    if (target.exists()) target.delete()
    if (!source.renameTo(target)) {
      throw IOException("Failed to rename ${source.name} -> ${target.name}")
    }
  }

  override fun syncDirectory(dir: File) {
    // No-op on desktop JVM test filesystems.
  }

  override fun deleteQuietly(file: File) {
    deleteQuietlyCommon(file)
  }
}

class InstalledPlanStoreTest {
  private fun newTempDir(): File = Files.createTempDirectory("tawt-plan-store-test-").toFile()

  private fun makePlan(
    planId: String,
    planGeneration: Long,
    startMs: Long = 1_767_268_800_000L,
  ): TransitionPlan {
    val endMs = startMs + 1_500_000L
    return TransitionPlan(
      schemaVersion = 1,
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(
          segmentIndex = 0,
          segmentId = "$planId:0",
          mode = NativeTimerMode.POMODORO,
          cycleCount = 0,
          startMs = startMs,
          endMs = endMs,
          durationSeconds = 1_500,
          autoStartNext = false,
        ),
      ),
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.SHORT_BREAK,
        cycleCount = 0,
        remainingSeconds = 300,
        stopReason = TransitionPlanStopReason.AUTO_START_DISABLED,
      ),
    )
  }

  @Test
  fun missingFileLoadsAsHealthyInactiveSnapshot() {
    val dir = newTempDir()
    try {
      val fileIO = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val store = InstalledPlanStore(fileIO)

      val status = store.load()
      assertEquals(InstalledPlanHealth.HEALTHY, status.health)
      assertFalse(status.active)
      assertNull(status.planId)
      assertNull(status.planGeneration)
      assertNull(status.currentSegmentIndex)
      assertEquals(-1L, status.highestPlanGeneration)
      assertFalse(status.activeAlarmArmed)
      assertEquals(0L, status.fileSizeBytes)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun installReplaceAndReloadPersistAtomicallyAcrossInstances() {
    val dir = newTempDir()
    try {
      val fileIO1 = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val store1 = InstalledPlanStore(fileIO1)

      val plan1 = makePlan("plan-A", 1L)
      val r1 = store1.installValidatedPlan(plan1)
      assertTrue(r1.installed)
      assertTrue(r1.status.active)
      assertEquals("plan-A", r1.status.planId)
      assertEquals(1L, r1.status.planGeneration)
      assertEquals(0, r1.status.currentSegmentIndex)
      assertEquals(1, r1.status.segmentCount)
      assertEquals(1L, r1.status.highestPlanGeneration)
      assertFalse(r1.status.activeAlarmArmed)
      assertTrue(fileIO1.targetFile.exists())
      assertTrue(fileIO1.listOrphanedTempFiles().isEmpty())

      // Replace with higher generation.
      val plan2 = makePlan("plan-B", 2L)
      val r2 = store1.installValidatedPlan(plan2)
      assertEquals("plan-B", r2.status.planId)
      assertEquals(2L, r2.status.planGeneration)

      // Reload from fresh store instance.
      val fileIO2 = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val store2 = InstalledPlanStore(fileIO2)
      val reloaded = store2.getSnapshot()
      assertTrue(reloaded.active)
      assertEquals(plan2, reloaded.plan)
      assertEquals(0, reloaded.currentSegmentIndex)
      assertEquals(2L, reloaded.highestPlanGeneration)
      assertFalse(reloaded.activeAlarmArmed)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun rejectsStaleOrDuplicateGenerationInstall() {
    val dir = newTempDir()
    try {
      val fileIO = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val store = InstalledPlanStore(fileIO)
      store.installValidatedPlan(makePlan("plan-5", 5L))

      assertPlanError(PlanErrorCode.PLAN_STALE_GENERATION) {
        store.installValidatedPlan(makePlan("plan-4", 4L))
      }
      assertPlanError(PlanErrorCode.PLAN_STALE_GENERATION) {
        store.installValidatedPlan(makePlan("plan-5", 5L))
      }
      assertPlanError(PlanErrorCode.PLAN_GENERATION_CONFLICT) {
        store.installValidatedPlan(makePlan("plan-other", 5L))
      }

      // Active plan remains intact.
      assertEquals("plan-5", store.getStatus().planId)
      assertEquals(5L, store.getStatus().planGeneration)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun cancelMarksInactivePreservesTombstoneAndBlocksRevival() {
    val dir = newTempDir()
    try {
      val fileIO = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val store = InstalledPlanStore(fileIO)
      store.installValidatedPlan(makePlan("plan-3", 3L))

      // Reject cancelling newer active plan with older generation.
      assertPlanError(PlanErrorCode.PLAN_STALE_GENERATION) {
        store.cancelPlan(2L, "userPaused")
      }
      assertTrue(store.getStatus().active)

      // Cancel matching generation.
      val cancelled = store.cancelPlan(3L, "userPaused")
      assertTrue(cancelled.cancelled)
      assertTrue(cancelled.wasActive)
      assertEquals("userPaused", cancelled.reason)
      assertFalse(cancelled.status.active)
      assertNull(cancelled.status.planId)
      assertEquals(3L, cancelled.status.highestPlanGeneration)

      // Idempotent duplicate cancel for same generation.
      val dupCancel = store.cancelPlan(3L, "userPaused")
      assertFalse(dupCancel.cancelled)
      assertFalse(dupCancel.wasActive)
      assertEquals(3L, dupCancel.status.highestPlanGeneration)

      // Cannot revive cancelled generation.
      assertPlanError(PlanErrorCode.PLAN_STALE_GENERATION) {
        store.installValidatedPlan(makePlan("plan-3-revive", 3L))
      }

      // Advancing tombstone while inactive blocks late install of generation 4.
      val tombstone = store.cancelPlan(4L, "preCancelled")
      assertTrue(tombstone.cancelled)
      assertFalse(tombstone.wasActive)
      assertEquals(4L, tombstone.status.highestPlanGeneration)

      assertPlanError(PlanErrorCode.PLAN_STALE_GENERATION) {
        store.installValidatedPlan(makePlan("plan-4-late", 4L))
      }
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun corruptFileRemainsUntouchedAndFailsClosed() {
    val dir = newTempDir()
    try {
      val fileIO = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, TempPlanFileOps())
      val corruptContent = "{corrupt-plan-data"
      fileIO.targetFile.writeText(corruptContent, StandardCharsets.UTF_8)

      val store = InstalledPlanStore(fileIO)
      val status = store.load()
      assertEquals(InstalledPlanHealth.CORRUPT, status.health)
      assertEquals(PlanErrorCode.PLAN_STORAGE_CORRUPT, status.errorCode)
      assertFalse(status.active)

      assertPlanError(PlanErrorCode.PLAN_STORAGE_CORRUPT) {
        store.installValidatedPlan(makePlan("plan-1", 1L))
      }
      assertPlanError(PlanErrorCode.PLAN_STORAGE_CORRUPT) {
        store.cancelPlan(1L, "userPaused")
      }

      // Corrupt file on disk must never be deleted or overwritten.
      assertEquals(corruptContent, fileIO.targetFile.readText(StandardCharsets.UTF_8))
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun failedWriteDoesNotCorruptCommittedStateOrLeaveTempFiles() {
    val dir = newTempDir()
    try {
      val ops = TempPlanFileOps()
      val fileIO = AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, ops)
      val store = InstalledPlanStore(fileIO)

      val plan1 = makePlan("plan-1", 1L)
      store.installValidatedPlan(plan1)

      ops.failWrite = true
      assertPlanError(PlanErrorCode.PLAN_STORAGE_IO_ERROR) {
        store.installValidatedPlan(makePlan("plan-2", 2L))
      }
      assertTrue(fileIO.listOrphanedTempFiles().isEmpty())

      // Recover after I/O fault clears: disk still holds plan-1.
      ops.failWrite = false
      val reloaded = store.getSnapshot()
      assertTrue(reloaded.active)
      assertEquals(plan1, reloaded.plan)
    } finally {
      dir.deleteRecursively()
    }
  }

  private fun assertPlanError(expected: PlanErrorCode, block: () -> Unit) {
    try {
      block()
      fail("Expected InstalledPlanException($expected)")
    } catch (e: InstalledPlanException) {
      assertEquals(expected, e.errorCode)
    }
  }
}
