package im.nfc.ccid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class CcidMessageTest {
    @Test
    fun slotStatusDistinguishesEmptyFromUnpoweredAndFailedCommands() {
        fun status(value: Int) = CcidRdrToPcMessage.parseHeader(
            byteArrayOf(0x81.toByte(), 0, 0, 0, 0, 0, 1, value.toByte(), 0, 0)
        ).checkedSlotStatus()

        assertEquals(1, status(1))
        assertEquals(2, status(2))
        assertThrows(CcidException::class.java) { status(0x42) }
    }

    @Test
    fun parseHeaderReadsLittleEndianLength() {
        val message = CcidRdrToPcMessage.parseHeader(
            byteArrayOf(
                0x80.toByte(),
                0x34, 0x12, 0x00, 0x00,
                0x00, 0x07, 0x00, 0x00, 0x00
            )
        )

        assertEquals(0x1234, message.length)
        assertEquals(0x07, message.seq.toInt())
    }

    @Test
    fun parseHeaderRejectsTruncatedHeaders() {
        assertThrows(CcidException::class.java) {
            CcidRdrToPcMessage.parseHeader(ByteArray(9))
        }
    }

    @Test
    fun parseHeaderRejectsOversizedResponses() {
        assertThrows(CcidException::class.java) {
            CcidRdrToPcMessage.parseHeader(
                byteArrayOf(
                    0x80.toByte(),
                    0x01, 0x00, 0x10, 0x00,
                    0x00, 0x00, 0x00, 0x00, 0x00
                )
            )
        }
    }
}
