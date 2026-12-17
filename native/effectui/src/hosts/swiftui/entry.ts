// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import "effect-swiftui/runtime"
import * as Cause from "effect/Cause"
import * as Effect from "effect/Effect"
import * as Exit from "effect/Exit"
import * as Fiber from "effect/Fiber"
import * as Layer from "effect/Layer"
import * as Scope from "effect/Scope"
import * as Renderer from "effect/ui/Renderer"
import { type Bridge, makeHost, type NativeNode, SwiftUI } from "effect-swiftui"
import {
  ObeliskApp,
  ObeliskDomainLayer,
  PORTABLE_VOCABULARY_NAME
} from "../../app/index.js"
import { makeSwiftHostLayer } from "./bridge.js"

export interface SwiftUISurfaceBridge extends Bridge {
  __suHot?: true | undefined
  __suUnmount?: (() => Promise<void> | void) | undefined
}

export function createPortableSwiftUIHost(
  bridge: SwiftUISurfaceBridge
): Renderer.Host<NativeNode> {
  const baseHost = makeHost(bridge)
  const elements = [PORTABLE_VOCABULARY_NAME, "swiftui"] as const
  if (bridge.__suHot === true) {
    return {
      ...baseHost,
      elements,
      hot: true
    }
  }
  return {
    ...baseHost,
    elements
  }
}

export function mountObeliskOnSwiftUI(bridge: SwiftUISurfaceBridge) {
  const host = createPortableSwiftUIHost(bridge)
  const liveLayer = ObeliskDomainLayer.pipe(
    Layer.provideMerge(makeSwiftHostLayer(bridge))
  )

  const mountTree = Effect.gen(function*() {
    const env = yield* Layer.build(liveLayer)
    return yield* Renderer.mount(ObeliskApp, {}, bridge.__suRoot, {
      fallback: (failure, h) =>
        h.stack
          .prop("style", { spacing: 8, alignment: "leading", padding: 16 })
          .children(
            h.label
              .prop("value", "Obelisk UI encountered an unexpected error")
              .prop("bold", true),
            h.label
              .prop("value", Cause.pretty(failure.cause))
              .prop("fontDesign", "monospaced")
              .prop("textSelectable", true)
          )
    }).pipe(
      Effect.provide(env),
      Effect.provideService(Renderer.Renderer, { host }),
      Effect.provideService(SwiftUI, bridge)
    )
  })

  const onClose = bridge.__suOnClose
  if (!onClose) {
    return mountTree
  }

  return Effect.gen(function*() {
    const scope = Scope.makeUnsafe()
    let reason: Exit.Exit<unknown, unknown> = Exit.void
    const release = yield* Effect.cached(
      Effect.suspend(() => Scope.close(scope, reason))
    )
    yield* Effect.acquireRelease(
      Effect.sync(() => onClose(() => Effect.runPromise(release))),
      (unsubscribe, exit) => {
        reason = exit
        return Effect.ensuring(release, Effect.sync(unsubscribe))
      }
    )
    return yield* Scope.provide(mountTree, scope)
  })
}

export function startObeliskSwiftUI(
  bridge: SwiftUISurfaceBridge
): () => Promise<void> {
  if (!bridge.__suRoot) {
    throw new Error("effect-swiftui: Obelisk requires an EffectSwiftUISurface (__suRoot)")
  }

  const previous = bridge.__suUnmount?.()
  const lifetime = Effect.scoped(
    Effect.andThen(mountObeliskOnSwiftUI(bridge), Effect.never)
  )

  const fiber = Effect.runFork(
    previous === undefined
      ? lifetime
      : Effect.andThen(
          Effect.uninterruptible(Effect.promise(() => Promise.resolve(previous))),
          lifetime
        )
  )

  const initialExit = fiber.pollUnsafe()
  if (initialExit?._tag === "Failure") {
    throw Cause.squash(initialExit.cause)
  }

  let closing: Promise<void> | undefined
  const unmount = () =>
    (closing ??= Effect.runPromise(Fiber.interrupt(fiber)).finally(() => {
      if (bridge.__suUnmount === unmount) {
        delete bridge.__suUnmount
      }
    }))

  bridge.__suUnmount = unmount
  return unmount
}

const globalSurface = globalThis as typeof globalThis & Partial<SwiftUISurfaceBridge>
if (globalSurface.__suRoot !== undefined) {
  startObeliskSwiftUI(globalSurface as SwiftUISurfaceBridge)
}
