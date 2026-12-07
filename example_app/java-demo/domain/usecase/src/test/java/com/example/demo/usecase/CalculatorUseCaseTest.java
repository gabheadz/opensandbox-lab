package com.example.demo.usecase;

import com.example.demo.model.Operands;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class CalculatorUseCaseTest {

    private final CalculatorUseCase useCase = new CalculatorUseCase();

    @Test
    void addShouldReturnSumOfOperands() {
        Operands op = new Operands(3, 4);

        int result = useCase.add(op);

        assertEquals(7, result);
    }

    @Test
    void subtractShouldReturnDifferenceOfOperands() {
        Operands op = new Operands(10, 4);

        int result = useCase.subtract(op);

        assertEquals(6, result);
    }

    @Test
    void multiplyShouldReturnProductOfOperands() {
        Operands op = new Operands(3, 4);

        int result = useCase.multiply(op);

        assertEquals(12, result);
    }

    @Test
    void divideShouldReturnQuotientOfOperands() {
        Operands op = new Operands(10, 2);

        int result = useCase.divide(op);

        assertEquals(5, result);
    }

    @Test
    void divideByZeroShouldThrowArithmeticException() {
        Operands op = new Operands(10, 0);

        assertThrows(ArithmeticException.class, () -> useCase.divide(op));
    }

    @Test
    void addShouldThrowArithmeticExceptionOnOverflow() {
        Operands op = new Operands(Integer.MAX_VALUE, 1);

        assertThrows(ArithmeticException.class, () -> useCase.add(op));
    }

    @Test
    void subtractShouldThrowArithmeticExceptionOnOverflow() {
        Operands op = new Operands(Integer.MIN_VALUE, 1);

        assertThrows(ArithmeticException.class, () -> useCase.subtract(op));
    }

    @Test
    void multiplyShouldThrowArithmeticExceptionOnOverflow() {
        Operands op = new Operands(Integer.MAX_VALUE, 2);

        assertThrows(ArithmeticException.class, () -> useCase.multiply(op));
    }
}
