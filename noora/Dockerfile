# Noora Health build of Mathesar: the official release image plus the audit
# trail patch. Build it from the repository root:
#
#   docker build -f noora/Dockerfile -t noorahealth/mathesar:0.12.0-audit .
#
# Keep the FROM tag equal to the release this branch is based on. When you
# move the branch to a new release, change both together, because the files
# copied below replace that release's versions.
FROM mathesar/mathesar:0.12.0

COPY db/connection.py /code/db/connection.py
COPY mathesar/models/base.py /code/mathesar/models/base.py
COPY noora/audit /code/noora/audit
