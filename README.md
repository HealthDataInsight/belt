# ETL/ELT Mapper and Prototyper

A browser-based tool for building and previewing [ndr_import](https://github.com/NHSDigital/ndr_import)
mapping files against real source data, without needing a full ETL pipeline running.

## Running a transform from the CLI

The same mapping engine the browser preview uses is also available as a plain CLI command, for
running a real transformation as a step in an orchestration tool (Dagster, etc.):

```
docker build -t app --secret id=github_token,src=<(gh auth token) .

docker run --rm -v /path/to/data:/data -e SECRET_KEY_BASE_DUMMY=1 \
  app bin/transform /data/mapping.yml /data/source.csv /data/out.csv
```

`bin/transform MAPPING SOURCE OUTPUT [DELIMITER]` reads `SOURCE` (unpacking it first if it's a
`.zip`/`.7z` archive), runs it through `MAPPING`, and writes the result as CSV to `OUTPUT`.

The image runs in `RAILS_ENV=production` by default, which requires a secret key even for this
command -- pass either `SECRET_KEY_BASE_DUMMY=1` (as above) or a real `RAILS_MASTER_KEY`.
