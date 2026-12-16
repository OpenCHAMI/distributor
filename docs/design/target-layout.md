<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Target layout

The bucket holds one [rpm repository](https://rpm-software-management.github.io/createrepo_c/)
and one [Debian archive](https://wiki.debian.org/DebianRepository/Format) with a single suite,
`stable`, and component, `main`:

```text
rpm/packages/<fingerprint>/<sha256>/<file>.rpm   (the archive key that signed it, and the
                                                  signed file's sha256)
rpm/repodata/repomd.xml, repomd.xml.asc, ...
deb/pool/main/<first letter>/<name>/<file>.deb
deb/dists/stable/Release, InRelease, Release.gpg
deb/dists/stable/main/binary-<arch>/Packages, Packages.gz
deb/dists/stable/main/binary-<arch>/by-hash/SHA256/<sha256>   (each Packages file, by its hash)
keys/archive.asc                (and the other files in keys/ during a rotation)
```

- One repository per format, not per distribution release: the services ship static binaries.
- `Packages` exists for each deb architecture but `all`; architecture-independent packages are
  listed in every one.
- Metadata uses relative paths, so the bucket works behind any domain.
- Packages are immutable (cached for `package_max_age`), so a path never gets new bytes. An rpm
  signed again (by rekey, or a retried publish) gets a new path rather than overwriting the old
  one, and each keyring build is released as its build time (Unix seconds), so a rebuild gets new
  filenames.
- `Release` says `Acquire-By-Hash`, so apt fetches each `Packages` file from `by-hash/`, under the
  hash `InRelease` lists, and those never change either. `Release` lists no SHA512, as Debian's
  doesn't: apt uses the strongest hash listed.
- Metadata and keys change, so they're cached for `metadata_max_age`, 300 by default
  ([deployment](../operations/deployment/README.md)).
- A file the metadata stops listing stays `removal_delay` seconds, for clients holding the older
  metadata ([pruning](pruning.md)).
- A client fetching a file the metadata no longer lists gets a 404: its metadata is older than
  `removal_delay`, and refreshing it fixes that ([using](../using/README.md)).

[Back to Design](README.md)
