# Architecture

## Layers

Lowest first:

1. `money`
2. `orders` and `store`
3. `report`
4. `app`

A module imports only from layers below it.

## Ports

No port is declared between `app` and `store`, so callers use `store` directly.
