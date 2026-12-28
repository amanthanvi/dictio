//! Make an indexed copy for an app bundle. The published pack stays
//! byte-for-byte reproducible and can still be used directly.

use dictio_core::Pack;
use std::{
    fs::File,
    io::{self, Write},
    path::Path,
};

fn main() -> io::Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [source, target] = args.as_slice() else {
        return Err(io::Error::other(
            "usage: mobile_pack input.dictio output.dictio",
        ));
    };
    prepare(Path::new(source), Path::new(target))
}

fn prepare(source: &Path, target: &Path) -> io::Result<()> {
    let mut file = File::open(source)?;
    let meta = file.metadata()?;
    let len = usize::try_from(meta.len()).map_err(|_| io::Error::other("pack too large"))?;
    if let Ok(other) = target.metadata() {
        #[cfg(unix)]
        let same = {
            use std::os::unix::fs::MetadataExt;
            meta.ino() == other.ino() && meta.dev() == other.dev()
        };
        #[cfg(not(unix))]
        let same = source.canonicalize()? == target.canonicalize()?;
        if same {
            return Err(io::Error::other("the app pack must be a separate file"));
        }
    }
    let pack = Pack::open(&file, 0, len)?;
    let index = pack.mobile_index()?;
    let dir = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(dir)?;
    let mut output = tempfile::NamedTempFile::new_in(dir)?;
    if io::copy(&mut file, &mut output)? != meta.len() {
        return Err(io::Error::other("dictionary changed during copy"));
    }
    output.write_all(&index)?;
    // An invalid optional index would silently fall back to the slower
    // dictionary walk. Detect it before replacing a good app copy.
    let staged = Pack::open(output.as_file(), 0, len + index.len())?;
    if !staged.has_mobile_index() {
        return Err(io::Error::other("could not verify the app index"));
    }
    drop(staged);
    output.as_file().set_permissions(meta.permissions())?;
    output.persist(target)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn never_replace_the_source_or_its_aliases() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("original");
        let alias = dir.path().join("alias");
        std::fs::write(&path, b"source").unwrap();
        std::fs::hard_link(&path, &alias).unwrap();
        assert!(prepare(&path, &path).is_err());
        #[cfg(unix)]
        assert!(
            prepare(&path, &alias)
                .unwrap_err()
                .to_string()
                .contains("separate")
        );
        assert_eq!(std::fs::read(&path).unwrap(), b"source");
        assert_eq!(std::fs::read(&alias).unwrap(), b"source");
    }

    #[test]
    fn invalid_input_leaves_an_existing_output_untouched() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source");
        let target = dir.path().join("target");
        std::fs::write(&source, b"not a pack").unwrap();
        std::fs::write(&target, b"previous").unwrap();
        assert!(prepare(&source, &target).is_err());
        assert_eq!(std::fs::read(target).unwrap(), b"previous");
    }
}
