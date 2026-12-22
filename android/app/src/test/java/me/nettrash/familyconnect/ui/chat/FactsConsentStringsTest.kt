/*
 * FactsConsentStringsTest.kt
 * Family Connect (Android)
 *
 * The consent screen's line about the family's facts ships in every
 * language this app ships (#262; docs/protocol.md, "Consenting to the
 * assistant"). Lint's MissingTranslation is a warning here, not a gate, so
 * this is the gate — and the line names the processor with exactly one
 * string argument everywhere.
 */

package me.nettrash.familyconnect.ui.chat

import com.google.common.truth.Truth.assertWithMessage
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Test

class FactsConsentStringsTest {

    private val locales = listOf(
        "values", "values-de", "values-es", "values-fr", "values-ja",
        "values-ru", "values-sr", "values-b+sr+Latn", "values-zh-rCN",
    )

    private val key = "s_consent_family_facts_sent"

    private fun strings(locale: String): Map<String, String> {
        val file = File("src/main/res/$locale/strings.xml").canonicalFile
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length).associate { i ->
            val node = nodes.item(i)
            node.attributes.getNamedItem("name").nodeValue to node.textContent
        }
    }

    @Test
    fun `the facts line names the processor once in all nine languages`() {
        val placeholder = Regex("""%(\d+\$)?[a-z]""")
        for (locale in locales) {
            val line = strings(locale)[key].orEmpty()
            assertWithMessage("$locale/$key").that(line).isNotEmpty()
            val found = placeholder.findAll(line).map { it.value }.toList()
            assertWithMessage("$locale/$key").that(found).isEqualTo(listOf("%1\$s"))
        }
    }
}
