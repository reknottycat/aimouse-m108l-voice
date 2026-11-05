import unittest
from mouse_audio import decode_packet, decode_packets

class MouseAudioTests(unittest.TestCase):
    def test_silence(self):
        packet = b'\xa5\x77\x41\x80\x00\x00\x00' + bytes(114)
        self.assertEqual(decode_packet(packet), bytes(456))
        self.assertEqual(decode_packets([packet, packet]), bytes(912))

    def test_invalid_packet(self):
        for packet in (b'', bytes(121), b'\xa5\x77\x41\x80\x59\x00\x00' + bytes(114)):
            with self.assertRaises(ValueError):
                decode_packet(packet)

if __name__ == '__main__':
    unittest.main()
