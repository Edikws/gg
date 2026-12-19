"""Local tests use a temporary publisher, a temporary webroot and no Docker or network."""
import base64
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('feed', Path(__file__).with_name('tb240-publish.py'))
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)


def b64(data):
    return base64.b64encode(data).decode()


class FeedTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.key = Path(cls.tmp.name) / 'test.pem'
        subprocess.run(['openssl', 'genpkey', '-quiet', '-algorithm', 'RSA', '-pkeyopt',
                        'rsa_keygen_bits:3072', '-out', cls.key], check=True)
        modulus = subprocess.check_output(['openssl', 'rsa', '-in', cls.key, '-modulus', '-noout'])
        n = bytes.fromhex(modulus.decode().split('=')[1])
        cls.xml = (f'<RSAKeyValue><Modulus>{b64(n)}</Modulus>'
                   '<Exponent>AQAB</Exponent></RSAKeyValue>').encode()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.state = self.root / 'private'
        self.dst = self.root / 'public/tb/menu-240'
        self.live = self.dst / 'release.json'
        self.original = self.root / 'public/tb/releases/release.json'
        self.original.parent.mkdir(parents=True)
        self.original.write_bytes(b'untouched')
        self.legacy = self.root / 'public/tb/releases-250/release.json'
        self.legacy.parent.mkdir()
        self.legacy.write_bytes(b'untouched')
        self.other_menu = self.root / 'public/tb/menu-250/release.json'
        self.other_menu.parent.mkdir()
        self.other_menu.write_bytes(b'untouched')
        pin = self.root / feed.PIN
        pin.parent.mkdir(parents=True)
        pin.write_bytes(self.xml)
        self.pack = self.root / 'pack-1'
        self.data = Path(__file__).with_name('Native240').joinpath('GameMenu.res').read_bytes()
        self.sha = feed.digest(self.data)
        self.blob = self.pack / 'files' / (self.sha + '.bin')
        self.blob.parent.mkdir(parents=True)
        self.blob.write_bytes(self.data)
        self.entry = dict(path='cstrike/resource/GameMenu.res', size=len(self.data), sha256=self.sha)
        self.raw = self.sign()

    def tearDown(self):
        self.assertEqual(self.original.read_bytes(), b'untouched')
        self.assertEqual(self.legacy.read_bytes(), b'untouched')
        self.assertEqual(self.other_menu.read_bytes(), b'untouched')
        for other in (self.original, self.legacy, self.other_menu):
            self.assertEqual(list(other.parent.iterdir()), [other])

    def sign(self, **changes):
        doc = dict(channel='TBClient-Menu-240-v1', revision=1, notes='Меню', files=[self.entry])
        doc.update(changes)
        payload = json.dumps(doc).encode()
        sig = subprocess.check_output(['openssl', 'dgst', '-sha256', '-sign', self.key], input=payload)
        raw = json.dumps(dict(payload=b64(payload), signature=b64(sig))).encode()
        (self.pack / 'release.json').write_bytes(raw)
        return raw

    def publish(self, write=True):
        with contextlib.redirect_stdout(io.StringIO()):
            feed.release(self.root, self.pack, feed.digest(self.xml), write, self.state)

    def test_isolated_channel_and_private_state(self):
        self.assertEqual(feed.STATE, Path('/opt/tbadmin-menu-240-v1'))
        for channel in ('TBClient-Menu-250-v1', 'TBClient-Windows-v1', 'TBClient-Windows-250-v1'):
            with self.subTest(channel=channel):
                self.sign(channel=channel)
                for mode in (False, True):
                    with self.assertRaisesRegex(ValueError, 'Wrong channel'):
                        self.publish(mode)
        self.assertFalse(self.dst.exists())
        self.assertFalse(self.state.exists())

    def test_only_menu_resource_is_allowed(self):
        for path in ('cstrike/cl_dlls/GameUI.dll', 'cstrike/resource/GameMenu.dll',
                     'cstrike/resource/../GameMenu.res', 'cstrike/resource/GameMenu.res.exe'):
            with self.subTest(path=path):
                self.sign(files=[dict(self.entry, path=path)])
                for mode in (False, True):
                    with self.assertRaisesRegex(ValueError, 'Only GameMenu'):
                        self.publish(mode)
        self.assertFalse(self.dst.exists())
        self.assertFalse(self.state.exists())

    def test_binary_renamed_as_menu_and_incomplete_menu(self):
        for data in [b'MZ\x00\x00', self.data.replace(b'ConnectToRandomServer', b''),
                     self.data.replace(b'OpenServerBrowser', b'')]:
            entry = dict(self.entry, sha256=feed.digest(data), size=len(data))
            (self.blob.parent / (entry['sha256'] + '.bin')).write_bytes(data)
            self.sign(files=[entry])
            with self.assertRaisesRegex(ValueError, 'Expected native GameMenu'):
                self.publish()
        self.assertFalse(self.dst.exists())

    def test_size_boundary(self):
        data = self.data.ljust(65536)
        entry = dict(self.entry, sha256=feed.digest(data), size=len(data))
        (self.blob.parent / (entry['sha256'] + '.bin')).write_bytes(data)
        self.sign(files=[entry])
        self.publish(False)
        for size in (0, 65537):
            self.sign(files=[dict(entry, size=size)])
            with self.assertRaisesRegex(ValueError, 'digest or size'):
                self.publish()
        self.assertFalse(self.dst.exists())

    def test_recheck_published_menu_without_republishing(self):
        self.publish()
        dst = self.dst / 'files' / self.blob.name
        before = self.live.stat().st_mtime_ns
        self.publish(False)
        self.assertEqual(before, self.live.stat().st_mtime_ns)
        with self.assertRaises(ValueError):
            self.publish()
        self.sign(notes='changed')
        with self.assertRaises(ValueError):
            self.publish(False)
        (self.pack / 'release.json').write_bytes(self.raw)
        dst.unlink()
        with self.assertRaisesRegex(ValueError, 'Incomplete published release'):
            self.publish(False)

    def test_check_publish_monotonic_and_reuse(self):
        self.publish(False)
        self.assertFalse(self.dst.exists())
        self.assertFalse(self.state.exists())
        self.publish()
        self.assertEqual(self.live.read_bytes(), self.raw)
        dst = self.dst / 'files' / self.blob.name
        self.assertEqual(dst.read_bytes(), self.data)
        inode = dst.stat().st_ino
        with self.assertRaises(ValueError):
            self.publish()
        newer = self.sign(revision=2)
        self.publish()
        self.assertEqual(dst.stat().st_ino, inode)
        self.assertEqual(self.live.read_bytes(), newer)
        self.live.unlink()
        self.sign(revision=1)
        with self.assertRaises(ValueError):
            self.publish()

    def test_recovery_after_interrupted_switch(self):
        self.publish()
        newer = self.sign(revision=2)
        switch = feed.os.replace

        def fail_switch(src, path):
            if path == self.live:
                raise OSError('interrupted')
            switch(src, path)

        with patch.object(feed.os, 'replace', side_effect=fail_switch), self.assertRaises(OSError):
            self.publish()
        self.assertEqual(self.live.read_bytes(), self.raw)
        self.sign(revision=2, notes='changed')
        with self.assertRaises(ValueError):
            self.publish()
        (self.pack / 'release.json').write_bytes(newer)
        self.publish()
        self.assertEqual(self.live.read_bytes(), newer)

    def test_signed_but_wrong(self):
        for changes in [dict(revision=True), dict(revision=0),
                        dict(files=[self.entry] * 2), dict(files=[dict(self.entry, path='cstrike.exe')]),
                        dict(files=[dict(self.entry, sha256='../wrong')]), dict(extra='x')]:
            with self.subTest(changes=changes):
                self.sign(**changes)
                with self.assertRaises(ValueError):
                    self.publish()
        self.assertFalse(self.dst.exists())

    def test_signature_duplicate_pin_and_corruption(self):
        env = json.loads(self.raw)
        env['signature'] = b64(bytes(384))
        for raw in [json.dumps(env).encode(), b'{"payload": "duplicate",' + self.raw[1:]]:
            (self.pack / 'release.json').write_bytes(raw)
            with self.assertRaises(ValueError):
                self.publish()
        (self.pack / 'release.json').write_bytes(self.raw)
        self.blob.write_bytes(b'invalid')
        with self.assertRaises(ValueError):
            self.publish()
        self.blob.write_bytes(self.data)
        (self.root / feed.PIN).write_bytes(self.xml.replace(b'AQAB', b'AQAA'))
        with self.assertRaises(ValueError):
            self.publish()
        self.assertFalse(self.dst.exists())

    def test_symlink_into_old_feed(self):
        for other in (self.original, self.other_menu):
            with self.subTest(target=other.parent.name):
                self.dst.symlink_to(other.parent, target_is_directory=True)
                with self.assertRaises(ValueError):
                    self.publish()
                self.dst.unlink()


if __name__ == '__main__':
    unittest.main()
