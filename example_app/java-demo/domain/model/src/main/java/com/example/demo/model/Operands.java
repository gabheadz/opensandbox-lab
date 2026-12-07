package com.example.demo.model;

import lombok.Getter;
import lombok.Setter;
import lombok.AllArgsConstructor;
import lombok.NoArgsConstructor;

/** Small arithmetic service used by the sandbox build demo. */
@AllArgsConstructor
@NoArgsConstructor
@Getter
@Setter
public class Operands {
    private int a;
    private int b;
}
