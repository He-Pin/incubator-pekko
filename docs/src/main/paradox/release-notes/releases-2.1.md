<!--
   Licensed to the Apache Software Foundation (ASF) under one or more
   contributor license agreements. See the NOTICE file distributed with
   this work for additional information regarding copyright ownership.
   The ASF licenses this file to You under the Apache License, Version 2.0
   (the "License"); you may not use this file except in compliance with
   the License. You may obtain a copy of the License at

      http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
-->

# Release Notes (2.1.x)

## 2.1.0 (unreleased)

### Stream TLS

The default for `pekko.stream.materializer.tls.engine` changes from `"legacy-actor"` to
`"graph-stage"` ([#4067](https://github.com/apache/pekko/issues/4067)). This also applies
when the setting is absent. The Scala and Java TLS factories use the same selection.

When cancellation closes an established session, the new default attempts to send plaintext
that the operator has already accepted. This can delay shutdown and affect which bytes reach
the peer. Check the @ref[TLS closing policies](../stream/stream-io.md#tls-closing-policies)
before upgrading. Existing `"legacy-actor"` overrides continue to work and retain the
2.0.x cancellation behavior.

To restore the previous engine temporarily, set the following in `application.conf` and
restart the application. A non-blank JVM property with the same name takes precedence.

```hocon
pekko.stream.materializer.tls.engine = "legacy-actor"
```

The legacy engine is deprecated in 2.1.0. [#4068](https://github.com/apache/pekko/issues/4068)
proposes removing it in the next major release.
