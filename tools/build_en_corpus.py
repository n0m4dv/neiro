#!/usr/bin/env python3
"""Собрать двунаправленный русско-английский corpus для neiromantik-v0.3.

Usage:
    python3 tools/build_en_corpus.py --out models/neiromantik/enru.core.txt

Формат на выходе — «голые» пары для build_dialog_corpus.py:

    Переведи на английский: Привет! Как дела?
    Hello! How are you?

    Translate to Russian: Hello! How are you?
    Привет! Как дела?

Явные префиксы нужны, чтобы перевод не конфликтовал с обычным русским
диалогом: модель видит отдельную задачу по первым словам промпта.
Все символы — из словаря V=215; пары короче окна T=128.
"""
from __future__ import annotations

import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# (русский, английский) — только частые, короткие и осмысленные фразы.
PAIRS: list[tuple[str, str]] = [
    # приветствия и диалог
    ("Привет!", "Hello!"),
    ("Привет! Как дела?", "Hello! How are you?"),
    ("Доброе утро!", "Good morning!"),
    ("Добрый день!", "Good afternoon!"),
    ("Добрый вечер!", "Good evening!"),
    ("Спокойной ночи!", "Good night!"),
    ("Пока!", "Goodbye!"),
    ("До встречи!", "See you!"),
    ("Хорошего дня!", "Have a nice day!"),
    ("Как тебя зовут?", "What is your name?"),
    ("Меня зовут Нейро.", "My name is Neiro."),
    ("Кто ты?", "Who are you?"),
    ("Я маленькая языковая модель.", "I am a small language model."),
    ("Как ваши дела?", "How are you doing?"),
    ("У меня всё хорошо.", "I am fine."),
    ("Спасибо!", "Thank you!"),
    ("Пожалуйста!", "You are welcome!"),
    ("Извини!", "Sorry!"),
    ("Да.", "Yes."),
    ("Нет.", "No."),
    ("Помоги мне.", "Help me."),
    ("Конечно!", "Of course!"),
    ("Я не понимаю.", "I do not understand."),
    ("Повтори, пожалуйста.", "Please repeat."),
    ("Говори медленнее.", "Speak slowly."),
    ("Что это?", "What is this?"),
    ("Где библиотека?", "Where is the library?"),
    ("Сколько это стоит?", "How much does it cost?"),
    ("Как погода?", "How is the weather?"),
    ("Сегодня солнечно и тепло.", "Today is sunny and warm."),
    ("Я люблю книги.", "I love books."),
    ("Мне нравится учиться.", "I like to learn."),
    ("Мы дружим.", "We are friends."),
    ("Давай работать вместе.", "Let us work together."),
    ("Что ты делаешь?", "What are you doing?"),
    ("Я разговариваю с тобой.", "I am talking to you."),
    ("Сколько тебе лет?", "How old are you?"),
    ("Я только учусь.", "I am still learning."),
    ("Это интересно.", "This is interesting."),
    ("Я согласен.", "I agree."),
    ("Не знаю.", "I do not know."),
    ("Где я?", "Where am I?"),
    ("Когда мы начнём?", "When will we start?"),
    ("Почему?", "Why?"),
    ("Потому что!", "Because!"),
    # числа и базовые слова
    ("один", "one"),
    ("два", "two"),
    ("три", "three"),
    ("четыре", "four"),
    ("пять", "five"),
    ("десять", "ten"),
    ("сто", "one hundred"),
    ("понедельник", "Monday"),
    ("вторник", "Tuesday"),
    ("среда", "Wednesday"),
    ("четверг", "Thursday"),
    ("пятница", "Friday"),
    ("суббота", "Saturday"),
    ("воскресенье", "Sunday"),
    ("красный", "red"),
    ("синий", "blue"),
    ("зелёный", "green"),
    ("большой", "big"),
    ("маленький", "small"),
    ("хороший", "good"),
    ("плохой", "bad"),
    ("быстро", "fast"),
    ("медленно", "slow"),
    ("дом", "house"),
    ("книга", "book"),
    ("школа", "school"),
    ("учитель", "teacher"),
    ("студент", "student"),
    ("друг", "friend"),
    ("работа", "work"),
    ("время", "time"),
    ("день", "day"),
    ("год", "year"),
    ("вода", "water"),
    ("огонь", "fire"),
    ("солнце", "sun"),
    ("луна", "moon"),
    # математика и анализ
    ("Что такое математика?", "What is mathematics?"),
    ("Математика - наука о числах.", "Mathematics is the science of numbers."),
    ("Что такое число?", "What is a number?"),
    ("Число - это количество.", "A number is a quantity."),
    ("Сложение", "Addition"),
    ("Вычитание", "Subtraction"),
    ("Умножение", "Multiplication"),
    ("Деление", "Division"),
    ("Что такое производная?", "What is a derivative?"),
    ("Производная - скорость изменения.", "The derivative is the rate of change."),
    ("Что такое интеграл?", "What is an integral?"),
    ("Интеграл - площадь под кривой.", "The integral is the area under the curve."),
    ("Что такое предел?", "What is a limit?"),
    ("Предел - значение, к которому стремится функция.", "A limit is the value a function approaches."),
    ("Что такое алгоритм?", "What is an algorithm?"),
    ("Алгоритм - последовательность шагов.", "An algorithm is a sequence of steps."),
    ("НОД - наибольший общий делитель.", "GCD is the greatest common divisor."),
    ("Градиент - вектор частных производных.", "The gradient is a vector of partial derivatives."),
    ("Ряд - сумма бесконечной последовательности.", "A series is the sum of an infinite sequence."),
    ("Реши уравнение.", "Solve the equation."),
    ("Найди производную.", "Find the derivative."),
    ("Вычисли интеграл.", "Compute the integral."),
    ("Докажи теорему.", "Prove the theorem."),
    ("Ответ правильный.", "The answer is correct."),
    ("Ответ неверный.", "The answer is wrong."),
]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="models/neiromantik/enru.core.txt")
    args = ap.parse_args()

    lines = [
        "# Корпус «английский через русский» для линии neiromantik-v0.3.",
        "# Формат: пара промпт/ответ с явным префиксом задачи перевода.",
        "# Символы только из словаря V=215; пары короче окна T=128.",
        "",
    ]
    for ru, en in PAIRS:
        lines.append(f"Переведи на английский: {ru}")
        lines.append(en)
        lines.append("")
        lines.append(f"Translate to Russian: {en}")
        lines.append(ru)
        lines.append("")
    out = ROOT / args.out
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"enru corpus: {len(PAIRS) * 2} pairs -> {out}")


if __name__ == "__main__":
    main()
