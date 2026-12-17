package com.lirvelo.app

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class LirveloWidgetPreviewTest {
    private val main = File("src/main")
    private val parser = DocumentBuilderFactory.newInstance().apply {
        isNamespaceAware = true
        setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
    }.newDocumentBuilder()

    private fun xml(path: String) = parser.parse(File(main, path)).documentElement
    private fun Element.android(name: String) =
        getAttributeNS("http://schemas.android.com/apk/res/android", name)

    private fun Element.elements(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return List(nodes.length) { nodes.item(it) as Element }
    }

    private fun resource(ref: String, type: String): Element {
        require(ref.startsWith("@$type/")) { "Expected @$type/ reference, got '$ref'" }
        return xml("res/${ref.drop(1)}.xml")
    }

    private fun strings(dir: String) = xml("res/$dir/strings.xml").elements("string")
        .associate { "@string/" + it.getAttribute("name") to it.textContent.trim() }

    private val providers = xml("AndroidManifest.xml").elements("receiver").mapNotNull { receiver ->
        val metadata = receiver.elements("meta-data").singleOrNull {
            it.android("name") == "android.appwidget.provider"
        } ?: return@mapNotNull null
        receiver.android("label") to resource(metadata.android("resource"), "xml")
    }

    private fun assertDark(ref: String) {
        val shape = resource(ref, "drawable")
        assertEquals("Opaque dark surface for $ref", "#14181F", shape.elements("solid").single().android("color"))
        assertTrue("Rounded corners for $ref", shape.elements("corners").isNotEmpty())
    }

    @Test
    fun fiveDistinctPreviewsAndInitialLayoutsHaveDarkSurfacesBeforeBinding() {
        assertEquals(5, providers.size)
        val layouts = mutableSetOf<String>()
        for ((label, provider) in providers) {
            assertEquals("appwidget-provider", provider.tagName)
            for (attr in listOf("initialLayout", "previewLayout")) {
                val ref = provider.android(attr)
                assertTrue("$label reuses $ref", layouts.add(ref))
                val root = resource(ref, "layout")
                assertDark(root.android("background"))
                // The runtime tint layer must not cover the dark root with white.
                root.elements("ImageView").filter { it.android("id") == "@+id/sw_bg" }
                    .forEach { assertDark(it.android("src")) }
            }
        }
    }

    @Test
    fun allPickerLabelsDescriptionsAndSampleStringsExistInBothLocales() {
        val en = strings("values")
        val tr = strings("values-tr")
        assertEquals(5, providers.map { it.first }.distinct().size)
        for ((label, provider) in providers) {
            val description = provider.android("description")
            assertEquals(label.replace("widget_label_", "widget_desc_"), description)
            for (key in listOf(label, description)) {
                assertTrue(key, !en[key].isNullOrBlank() && !tr[key].isNullOrBlank())
                assertNotEquals(key, en[key], tr[key])
            }
            val preview = resource(provider.android("previewLayout"), "layout")
            val texts = preview.elements("TextView").map { it.android("text") }
            for (key in texts.filterNot { it in listOf("1", "2", "3") }) {
                assertTrue("$label: $key", !en[key].isNullOrBlank() && !tr[key].isNullOrBlank())
            }
            assertTrue(label, texts.containsAll(listOf("@string/widget_sample_title", "@string/widget_sample_artist")))
            val images = preview.elements("ImageView").map { it.android("src") }
            assertTrue(label, "@drawable/lirvelo_widget_preview_cover" in images)
            assertTrue(label, "@drawable/lirvelo_w_ic_play" in images)
        }
    }

    @Test
    fun upNextHasThreeNumberedTracksWithTitlesAndArtists() {
        val provider = providers.single { it.first == "@string/widget_label_up_next_desk" }.second
        val rows = resource(provider.android("previewLayout"), "layout").elements("LinearLayout")
        for (i in 1..3) {
            val expected = listOf("$i", "@string/widget_sample_title_$i", "@string/widget_sample_artist_$i")
            assertTrue("Missing track $i", rows.any { row ->
                row.android("visibility") != "gone" &&
                    row.elements("TextView").map { it.android("text") } == expected
            })
        }
    }
}
