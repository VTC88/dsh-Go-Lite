package io.github.ccch1mneyyy.dsh_app.links

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/** The app owns dshlite://, not DSH Go's dshgo:// (they must coexist on one phone). */
class LinksManifestTest {
    private fun manifest(): Element =
        DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement

    private fun Element.children(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    @Test fun nativeSchemeMatchesTheDartAndManifestConstants() {
        assertEquals("dshlite", LinksPlugin.SCHEME)
        val text = File("src/main/AndroidManifest.xml").readText()
        assertTrue(text.contains("<data android:scheme=\"dshlite\" />"))
        assertFalse(text.contains("<data android:scheme=\"dshgo\""))
    }

    @Test fun theTrampolineOnlyClaimsDshLiteLinks() {
        val app = manifest().children("application").single()
        val trampoline = app.children("activity").single {
            it.getAttribute("android:name") == ".links.LinkTrampolineActivity"
        }
        val schemes = trampoline.getElementsByTagName("data")
            .let { nodes -> (0 until nodes.length).map { (nodes.item(it) as Element).getAttribute("android:scheme") } }
            .filter { it.isNotEmpty() }
        assertEquals(listOf("dshlite"), schemes)
    }
}
