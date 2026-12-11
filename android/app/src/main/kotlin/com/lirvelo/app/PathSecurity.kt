package com.lirvelo.app

import java.io.File

/**
 * Pure CWE-22 path boundary validation helpers extracted for unit testability.
 */
object PathSecurity {
    fun resolvePathInsideDirectory(rawPath: String?, allowedDir: File): File? {
        if (rawPath.isNullOrBlank() || rawPath.contains('\u0000')) return null
        return try {
            val canonicalAllowedDir = allowedDir.canonicalFile
            val allowedPrefix = if (canonicalAllowedDir.path.endsWith(File.separator)) {
                canonicalAllowedDir.path
            } else {
                canonicalAllowedDir.path + File.separator
            }
            val candidate = File(rawPath).canonicalFile
            if (candidate.path.startsWith(allowedPrefix)) candidate else null
        } catch (_: Exception) {
            null
        }
    }

    fun validateCoverOutputPath(rawPath: String?, allowedDir: File): File? {
        val candidate = resolvePathInsideDirectory(rawPath, allowedDir) ?: return null
        val validExt = candidate.name.endsWith(".jpg", ignoreCase = true) ||
            candidate.name.endsWith(".jpeg", ignoreCase = true)
        return if (validExt) candidate else null
    }

    fun resolvePathInsideAnyDirectory(rawPath: String?, allowedDirs: List<File>): File? {
        for (dir in allowedDirs) {
            val match = resolvePathInsideDirectory(rawPath, dir)
            if (match != null) return match
        }
        return null
    }
}
