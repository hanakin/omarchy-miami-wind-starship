"""Check the prompt's top bar never renders wider than the terminal.

starship.toml runs ~/.config/starship/bar.sh, and this repo is installed at
~/.config/starship, so the fake HOME links that path to this repo.
Run with: python3 tests/test_prompt_width.py
"""
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BRANCH = 'feature/a-long-branch-name-that-keeps-going'


@unittest.skipUnless(shutil.which('starship') and shutil.which('git'), 'needs starship and git')
class PromptWidthTests(unittest.TestCase):
    def bar(self, home, cwd, width, *flags, **overrides):
        env = dict(os.environ, HOME=str(home), STARSHIP_CONFIG=str(ROOT / 'starship.toml'),
                   TERM='xterm-256color', STARSHIP_SHELL='sh', MIAMI_WIND_COLS=str(width), PWD=str(cwd))
        env.update(overrides)
        out = subprocess.run(['starship', 'prompt', f'--terminal-width={width}', *flags],
                             cwd=cwd, env=env, capture_output=True, text=True, check=True).stdout
        return re.sub(r'\x1b\[[0-9;]*m', '', out).strip('\n').split('\n')[0]

    def test_bar_fits_terminal_width(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            (home / '.config').mkdir()
            (home / '.config/starship').symlink_to(ROOT)
            repo = home / 'project'
            repo.mkdir()
            (repo / 'package.json').write_text('{"version": "1.2.3"}')
            subprocess.run(['git', 'init', '-q', '-b', BRANCH], cwd=repo, check=True)
            for cwd in (home, repo):
                for width in (60, 80, 100, 200):
                    with self.subTest(cwd=cwd.name, width=width):
                        self.assertLessEqual(len(self.bar(home, cwd, width)), width)
            self.assertIn('PM', self.bar(home, repo, 200).replace('AM', 'PM'))
            self.assertIn('1.2.3', self.bar(home, repo, 200))
            self.assertIn(BRANCH, self.bar(home, repo, 200))
            # Status and duration reach the right strip only through starship's own arguments.
            self.assertIn(' 1 ', self.bar(home, repo, 200, '--status=1'))
            self.assertNotIn(' 1 ', self.bar(home, repo, 200, '--status=0'))
            self.assertIn(' 5s ', self.bar(home, repo, 200, '--cmd-duration=5000'))
            self.assertNotIn(' 2s ', self.bar(home, repo, 200, '--cmd-duration=2000'))

    def simulate_share(self, home, share):
        # Simulate an SMB mount without changing the host's mounts.
        scripts = home / '.config/starship'
        scripts.mkdir(parents=True)
        mounts = home / 'mounts'
        source = (ROOT / 'bar.sh').read_text().replace('/proc/self/mounts', str(mounts))
        (scripts / 'bar.sh').write_text(source)
        escaped = str(share).replace(' ', r'\040')
        mounts.write_text(f'//server/share {escaped} cifs rw 0 0\n')
        return mounts

    def test_network_symlink_and_mount_formats(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary).resolve()
            share = home / 'network share'
            repo = share / 'repo'
            repo.mkdir(parents=True)
            alias = home / 'alias'
            alias.symlink_to(share)
            subprocess.run(['git', 'init', '-q', '-b', 'work'], cwd=repo, check=True)
            (repo / 'package.json').write_text('{"version":"2.3.4"}')
            subprocess.run(['git', 'add', 'package.json'], cwd=repo, check=True)
            (repo / 'new').touch()

            mounts = self.simulate_share(home, share)
            mount = home / 'mount'
            mount.write_text('#!/bin/sh\n[ "$1 $2" = "-t smbfs,nfs,afpfs" ] || exit 1\n'
                             f'echo "//server/share on {share} (smbfs, nodev, mounted by user)"\n')
            mount.chmod(0o755)
            for platform in ('Linux', 'macOS'):
                with self.subTest(platform=platform):
                    if platform == 'macOS':
                        mounts.unlink()
                    bar = self.bar(home, alias / 'repo', 160, PATH=f"{home}:{os.environ['PATH']}")
                    self.assertIn('~/alias/repo', bar)
                    self.assertIn('work  +1 ', bar)
                    self.assertNotIn('?1', bar)
                    self.assertIn('2.3.4', bar)

            # Keep a completed Git result even when a project tool stalls.
            node = home / 'node'
            node.write_text('#!/bin/sh\nexec sleep 3\n')
            node.chmod(0o755)
            bar = self.bar(home, alias / 'repo', 160, PATH=f"{home}:{os.environ['PATH']}")
            self.assertIn('work  +1 ', bar)
            self.assertNotIn('2.3.4', bar)

    def test_network_status_and_stalled_git(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary).resolve()
            repo = home / 'network share'
            repo.mkdir()
            subprocess.run(['git', 'init', '-q', '-b', 'work'], cwd=repo, check=True)
            tracked = repo / 'tracked'
            tracked.write_text('staged')
            subprocess.run(['git', 'add', 'tracked'], cwd=repo, check=True)
            tracked.write_text('edited')
            (repo / 'new').touch()

            mounts = self.simulate_share(home, home)
            self.assertIn('work  +1 !1 ', self.bar(home, repo, 160))

            git = home / 'git'
            # Even the fallback cannot rely on a responsive Git process.
            git.write_text('#!/bin/sh\nexec sleep 3\n')
            git.chmod(0o755)
            bar = self.bar(home, repo, 160, '--status=127', PATH=f"{home}:{os.environ['PATH']}")
            self.assertEqual(len(bar), 160)
            self.assertIn('network share', bar)
            self.assertIn(' work  ', bar)
            self.assertNotIn('+1', bar)
            self.assertIn(' 127 ', bar)

            subprocess.run(['git', '-c', 'user.name=test', '-c', 'user.email=test@example.org',
                            'commit', '-qm', 'initial'], cwd=repo, check=True)
            subprocess.run(['git', 'switch', '--detach', '-q'], cwd=repo, check=True)
            sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo, text=True)[:7]
            bar = self.bar(home, repo, 160, PATH=f"{home}:{os.environ['PATH']}")
            self.assertIn(f' {sha}  ', bar)

            linked = home / 'linked'
            subprocess.run(['git', 'worktree', 'add', '-q', '-b', 'topic/test', str(linked)],
                           cwd=repo, check=True)
            nested = linked / 'nested'
            nested.mkdir()
            bar = self.bar(home, nested, 160, PATH=f"{home}:{os.environ['PATH']}")
            self.assertIn(' topic/test  ', bar)

            mounts.write_text('')
            self.assertIn(' ?1 !1 ', self.bar(home, repo, 160))

    def test_status_and_duration_without_proc(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            scripts = home / '.config/starship'
            scripts.mkdir(parents=True)
            # Hide only the renderer's /proc reads; Linux ps still needs /proc.
            source = (ROOT / 'bar.sh').read_text()
            (scripts / 'bar.sh').write_text(source.replace('/proc/', str(home / 'no-proc') + '/'))
            binaries = home / 'bin'
            binaries.mkdir()
            ps = binaries / 'ps'
            # Simulate BSD ps truncating redirected output unless -ww is used.
            ps.write_text(f'#!/bin/sh\nif [ "$1" = -ww ]; then exec "{shutil.which("ps")}" "$@"; fi\n'
                          f'"{shutil.which("ps")}" "$@" | cut -c1-79\n')
            ps.chmod(0o755)
            for status in (0, 127):
                with self.subTest(status=status):
                    bar = self.bar(home, home, 200, '--keymap=viins', '--jobs=0', '--shlvl=1',
                                   f'--status={status}', '--cmd-duration=5000', MIAMI_WIND_COLS='',
                                   PATH=str(binaries) + os.pathsep + os.environ['PATH'])
                    self.assertEqual(len(bar), 200)
                    self.assertEqual(' 127 ' in bar, status == 127)
                    self.assertIn(' 5s ', bar)

    def test_locale_without_c_utf8(self):
        locales = subprocess.check_output(['locale', '-a'], text=True)
        utf8 = [name for name in locales.splitlines() if re.search(r'\.utf-?8$', name, re.IGNORECASE)]
        fallback = next((name for name in utf8 if not name.lower().startswith('c.')), None)
        preferred = next((name for name in utf8 if name.lower().startswith('c.')), None)
        if not fallback:
            self.skipTest('needs a UTF-8 locale other than C.UTF-8')
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            (home / '.config').mkdir()
            (home / '.config/starship').symlink_to(ROOT)
            binaries = home / 'bin'
            binaries.mkdir()
            locale = binaries / 'locale'
            date = binaries / 'date'
            date.write_text('#!/bin/sh\nprintf "%s\\n" "$LC_ALL" >> "$HOME/observed-locales"\n'
                            f'exec "{shutil.which("date")}" "$@"\n')
            date.chmod(0o755)
            choices = [(fallback, fallback)]
            if preferred:
                choices.append((fallback + '\n' + preferred, preferred))
            for available, expected in choices:
                locale.write_text("#!/bin/sh\nprintf '%s\\n' 'C' 'POSIX' '" + available + "'\n")
                locale.chmod(0o755)
                for width in (60, 200):
                    with self.subTest(locale=expected, width=width):
                        self.assertEqual(len(self.bar(home, home, width,
                                         LC_ALL='', LC_CTYPE='', LANG='',
                                         PATH=str(binaries) + os.pathsep + os.environ['PATH'])), width)
                observed = home / 'observed-locales'
                self.assertEqual(set(observed.read_text().splitlines()), {expected})
                observed.unlink()


if __name__ == '__main__':
    unittest.main()
