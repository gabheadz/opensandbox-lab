package com.example.demo.usecase;

import com.example.demo.model.Operands;

/** Small arithmetic service used by the sandbox build demo. */
public final class CalculatorUseCase {

    public int add(Operands op) {
        return Math.addExact(op.getA(), op.getB());
    }

    public int subtract(Operands op) {
        return Math.subtractExact(op.getA(), op.getB());
    }

    public int multiply(Operands op) {
        return Math.multiplyExact(op.getA(), op.getB());
    }

    public int divide(Operands op) {
        if (op.getB() == 0) {
            throw new ArithmeticException("division by zero");
        }
        return op.getA() / op.getB();
    }

}
