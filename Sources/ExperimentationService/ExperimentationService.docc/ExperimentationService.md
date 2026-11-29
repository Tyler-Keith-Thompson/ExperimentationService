# ``ExperimentationService``

<One sentence on what the package is.>

## Overview

<A paragraph on the package's shape: its value types, its errors, how its modules divide.>

`import ExperimentationService` imports every module. Each module also has its own documentation and can be
imported on its own.

```swift
import ExperimentationService

let greeting = try Greeting(name: "Ada").formal().punctuated(with: "!")
print(greeting.text)  // Good day, Ada!
```

## Topics

### Modules

- ``/Greetings``
- ``/GreetingsUI``
