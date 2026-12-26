# Espresso, dialed in

A small notebook for better mornings. The goal is ==18 g in, 36 g out==, in about **28 seconds**. See also [[Ramen]].

> [!TIP]
> Change one thing at a time, and write it down before you taste it.

| Shot | Grind | Time | Taste |
|:--|:--|--:|:--|
| 1 | 14 | 19 s | Sour, thin |
| 2 | 11 | 34 s | Bitter |
| 3 | 12 | 28 s | *Sweet, like cherry* |

- [x] Clean the grinder
- [x] Weigh every shot
- [ ] Try the beans from Ethiopia

The ratio is $r = \frac{36}{18} = 2$, so:

```swift
let dose = 18.0
let yield = dose * 2   // 36 g in the cup
```

```mermaid
graph LR
  Grind --> Tamp --> Brew --> Taste
  Taste -- too sour --> Grind
```
