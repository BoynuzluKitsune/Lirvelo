package com.lirvelo.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class PathSecurityTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun acceptsValidFileInsideAllowedDirectory() {
        val coversDir = tempFolder.newFolder("covers")
        val target = File(coversDir, "album_1.jpg")

        val resolved = PathSecurity.validateCoverOutputPath(target.absolutePath, coversDir)
        assertNotNull(resolved)
        assertEquals(target.canonicalPath, resolved?.canonicalPath)
    }

    @Test
    fun acceptsValidFileInNestedSubdirectory() {
        val coversDir = tempFolder.newFolder("covers")
        val nested = File(File(coversDir, "nested"), "cover.JPEG")

        val resolved = PathSecurity.validateCoverOutputPath(nested.absolutePath, coversDir)
        assertNotNull(resolved)
        assertEquals(nested.canonicalPath, resolved?.canonicalPath)
    }

    @Test
    fun rejectsParentTraversalAttack() {
        val coversDir = tempFolder.newFolder("covers")
        val escaped = File(coversDir, "../secrets/key.jpg").path

        assertNull(PathSecurity.resolvePathInsideDirectory(escaped, coversDir))
        assertNull(PathSecurity.validateCoverOutputPath(escaped, coversDir))
    }

    @Test
    fun rejectsSiblingPrefixAttack() {
        val root = tempFolder.newFolder("files")
        val coversDir = File(root, "covers").apply { mkdirs() }
        val siblingEvilDir = File(root, "covers_evil").apply { mkdirs() }
        val evilFile = File(siblingEvilDir, "x.jpg")

        assertNull(PathSecurity.resolvePathInsideDirectory(evilFile.absolutePath, coversDir))
        assertNull(PathSecurity.validateCoverOutputPath(evilFile.absolutePath, coversDir))
    }

    @Test
    fun rejectsNullByteAndBlankPaths() {
        val coversDir = tempFolder.newFolder("covers")
        val withNull = File(coversDir, "valid.jpg\u0000.png").path

        assertNull(PathSecurity.resolvePathInsideDirectory(withNull, coversDir))
        assertNull(PathSecurity.validateCoverOutputPath(withNull, coversDir))
        assertNull(PathSecurity.resolvePathInsideDirectory(null, coversDir))
        assertNull(PathSecurity.resolvePathInsideDirectory("   ", coversDir))
        assertNull(PathSecurity.resolvePathInsideDirectory(coversDir.absolutePath, coversDir))
    }

    @Test
    fun validateCoverOutputPathRejectsNonJpegExtensions() {
        val coversDir = tempFolder.newFolder("covers")
        val pngFile = File(coversDir, "cover.png")
        val noExt = File(coversDir, "cover")

        assertNull(PathSecurity.validateCoverOutputPath(pngFile.absolutePath, coversDir))
        assertNull(PathSecurity.validateCoverOutputPath(noExt.absolutePath, coversDir))
    }

    @Test
    fun resolvePathInsideAnyDirectoryMatchesSecondRootOnly() {
        val dirA = tempFolder.newFolder("a")
        val dirB = tempFolder.newFolder("b")
        val fileInB = File(dirB, "art.jpg")
        val outside = File(tempFolder.root, "outside.jpg")

        val matched = PathSecurity.resolvePathInsideAnyDirectory(
            fileInB.absolutePath,
            listOf(dirA, dirB)
        )
        assertNotNull(matched)
        assertEquals(fileInB.canonicalPath, matched?.canonicalPath)
        assertNull(
            PathSecurity.resolvePathInsideAnyDirectory(outside.absolutePath, listOf(dirA, dirB))
        )
    }

    @Test
    fun validatesTrackCoversDirectoryAndRejectsTraversal() {
        val filesDir = tempFolder.newFolder("app_files")
        val trackCoversDir = File(filesDir, "track_covers").apply { mkdirs() }
        val validTrackCover = File(trackCoversDir, "track_42_12345.jpg")
        val escaped = File(trackCoversDir, "../playlist_covers/playlist_1.jpg").path

        val resolved = PathSecurity.validateCoverOutputPath(
            validTrackCover.absolutePath,
            trackCoversDir
        )
        assertNotNull(resolved)
        assertEquals(validTrackCover.canonicalPath, resolved?.canonicalPath)
        assertNull(PathSecurity.validateCoverOutputPath(escaped, trackCoversDir))
        assertNotNull(
            PathSecurity.resolvePathInsideAnyDirectory(
                validTrackCover.absolutePath,
                listOf(filesDir)
            )
        )
    }
}
