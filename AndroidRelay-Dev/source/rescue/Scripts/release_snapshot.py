from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import stat
import tempfile


def copy_regular(source, target, mode=0o644, maximum=512 * 1024 * 1024):
    source_fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        info = os.fstat(source_fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
            raise ValueError("Invalid release input file")
        target_fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
        with os.fdopen(target_fd, "wb") as output, os.fdopen(os.dup(source_fd), "rb") as input:
            size = 0
            while block := input.read(1024 * 1024):
                size += len(block)
                if size > maximum:
                    raise ValueError("Release input exceeds size limit")
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
            os.fchmod(output.fileno(), mode)
            if os.fstat(output.fileno()).st_nlink != 1:
                raise ValueError("Linked release snapshot")
    finally:
        os.close(source_fd)


@contextmanager
def bundle_snapshot(output):
    output = Path(output).absolute()
    if output.is_symlink() or (output.exists() and (not output.is_dir() or any(output.iterdir()))):
        raise ValueError("Release output must be an absent or empty, unlinked directory")
    output.parent.mkdir(parents=True, exist_ok=True)
    output = output.parent.resolve() / output.name
    stage = Path(tempfile.mkdtemp(prefix=".relay-release-", dir=output.parent))
    try:
        yield stage
        if output.is_symlink() or (output.exists() and (not output.is_dir() or any(output.iterdir()))):
            raise ValueError("Release output changed during packaging")
        stage.chmod(0o755)
        os.replace(stage, output)
    finally:
        if stage.exists():
            shutil.rmtree(stage)
