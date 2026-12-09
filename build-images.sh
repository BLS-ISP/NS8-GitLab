#!/bin/bash

#
# Copyright (C) 2023 Nethesis S.r.l.
# SPDX-License-Identifier: GPL-3.0-or-later
#

# Terminate on error
set -e

# Prepare variables for later use
images=()
# The image will be pushed to GitHub container registry
repobase="${REPOBASE:-ghcr.io/bls-isp}"
# Configure the image name
reponame="gitlab"

# Create a new empty container image
container=$(buildah from scratch)

# Reuse existing nodebuilder-gitlab container, to speed up builds
if ! buildah containers --format "{{.ContainerName}}" | grep -q nodebuilder-gitlab; then
    echo "Pulling NodeJS runtime..."
    buildah from --name nodebuilder-gitlab -v "${PWD}:/usr/src:Z" docker.io/library/node:22.23.5
fi

echo "Build static UI files with node..."
buildah run \
    --workingdir=/usr/src/ui \
    --env="NODE_OPTIONS=--openssl-legacy-provider" \
    nodebuilder-gitlab \
    sh -c "corepack enable && yarn install && yarn build"

# Clean bytecode, normalize LF line endings, and enforce executable permissions
find imageroot -name "__pycache__" -type d -exec rm -rf {} +
find imageroot -name "*.pyc" -delete
find imageroot -type f -exec sed -i 's/\r$//' {} +
chmod +x imageroot/actions/*/[0-9]* imageroot/update-module.d/* imageroot/bin/* imageroot/events/*/[0-9]*

# Add imageroot directory to the container image
buildah add "${container}" imageroot /imageroot
buildah add "${container}" ui/dist /ui
# Setup the entrypoint, ask to reserve three TCP ports with the label and set a rootless container
buildah config --entrypoint=/ \
    --label="org.nethserver.authorizations=traefik@node:routeadm cluster:accountconsumer node:fwadm idp@any:clientadm lemonldapng@any:clientadm authentik@any:clientadm keycloak@any:clientadm zitadel@any:clientadm" \
    --label="org.nethserver.tcp-ports-demand=3" \
    --label="org.nethserver.rootfull=0" \
    --label="org.nethserver.min-core=3.0.0" \
    --label="org.nethserver.volumes=gitlab-data gitlab-config gitlab-logs gitlab-runner-config" \
    --label="org.nethserver.images=docker.io/gitlab/gitlab-ce:19.6.3-ce.0 docker.io/gitlab/gitlab-runner:alpine-v19.6.2" \
    "${container}"
# Commit the image
buildah commit "${container}" "${repobase}/${reponame}"
buildah rm "${container}"

# Append the image URL to the images array
images+=("${repobase}/${reponame}")

#
# NOTICE:
#
# It is possible to build and publish multiple images.
#
# 1. create another buildah container
# 2. add things to it and commit it
# 3. append the image url to the images array
#

#
# Setup CI when pushing to Github. 
# Warning! docker::// protocol expects lowercase letters (,,)
if [[ -n "${CI}" ]]; then
    # Set output value for Github Actions
    printf "images=%s\n" "${images[*],,}" >> "${GITHUB_OUTPUT}"
else
    # Just print info for manual push
    printf "Publish the images with:\n\n"
    for image in "${images[@],,}"; do printf "  buildah push %s docker://%s:%s\n" "${image}" "${image}" "${IMAGETAG:-latest}" ; done
    printf "\n"
fi
