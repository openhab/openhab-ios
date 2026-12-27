# OpenHABCore

This package contains code shared between the main openHAB app and its extensions.

1. If you replace `Sources/OpenHABCore/openapi/openapi.json` with a newer spec from openHAB, re-apply the patch at the repository root afterwards: `git apply openapi-source.patch` (run from the repository root).
The patch adds the `X-OpenHAB-Source` header and the `source` query parameter to the item command endpoints, which openHAB describes from 5.1.
It also corrects the pages and widgets of the Main UI: the values in their `config` can have any type, not only objects, which openHAB describes from 5.2, and `timestamp` is read as a string, because openHAB writes its time zone without a colon (`+0100`), which the date format of the client does not describe.
The spec in this repository has further changes that the patch does not hold, so compare the two before you replace it.

1. Invoke the (CLI manually)[https://swiftpackageindex.com/apple/swift-openapi-generator/1.12.2/documentation/swift-openapi-generator/manually-invoking-the-generator-cli]
This is a work around to use openAPI in a package.

1. Clone the generator package locally with git clone https://github.com/apple/swift-openapi-generator

1. Run  ```cd swift-openapi-generator  && swift run swift-openapi-generator generate --config ../Sources/OpenHABCore/openapi/openapi-generator-config.yml --output-directory ../Sources/OpenHABCore/GeneratedSources/openapi ../Sources/OpenHABCore/openapi/openapi.json```

