import XCTest
@testable import MarkingAssistant

final class SchemeClarificationTests: XCTestCase {

    func testSchemeExtractionDecodesWithoutClarificationQuestions() throws {
        let json = """
        {
          "questions": [
            {
              "question_ref": "1(a)",
              "blank_page_index": 0,
              "anchor_x": 0.5,
              "anchor_y": 0.2,
              "question_text": "Find x.",
              "marking_criteria": "1M, 1A",
              "model_answer": "x = 4",
              "max_mark": 2.0
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(SchemeExtraction.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.questions.count, 1)
        XCTAssertNil(decoded.clarificationQuestions)
        XCTAssertNil(SchemeClarificationSession.sanitized(from: decoded.clarificationQuestions))
    }

    func testSchemeExtractionDecodesWithClarificationQuestions() throws {
        let json = """
        {
          "questions": [
            {
              "question_ref": "2(b)",
              "blank_page_index": 0,
              "anchor_x": 0.5,
              "anchor_y": 0.4,
              "question_text": "Calculate the force.",
              "marking_criteria": "2 marks",
              "model_answer": "12 N",
              "max_mark": 2.0
            }
          ],
          "clarification_questions": [
            {
              "id": "c1",
              "question_ref": "2(b)",
              "question": "Should missing units lose 1 mark?",
              "context": "The scheme shows 12 N without stating a unit penalty.",
              "options": [
                { "id": "a", "label": "Deduct 1 mark if unit is missing", "detail": "Standard physics policy" },
                { "id": "b", "label": "Award full marks without unit" }
              ],
              "recommended_option_id": "a"
            },
            {
              "id": "c2",
              "question_ref": "",
              "question": "How should rounding errors be handled?",
              "options": [
                { "id": "a", "label": "Accept 2 or 3 significant figures" },
                { "id": "b", "label": "Require exact 3 significant figures" }
              ],
              "recommended_option_id": "a"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(SchemeExtraction.self, from: Data(json.utf8))
        let session = try XCTUnwrap(SchemeClarificationSession.sanitized(from: decoded.clarificationQuestions))
        XCTAssertTrue(session.isPending)
        XCTAssertFalse(session.isSubmitted)
        XCTAssertEqual(session.questions.count, 2)
        XCTAssertEqual(session.questions[0].trimmedQuestionRef, "2(b)")
        XCTAssertEqual(session.questions[0].recommendedOption?.id, "a")
        XCTAssertNil(session.questions[1].trimmedQuestionRef)
    }

    func testSanitizedDropsMalformedQuestionsAndFallsBackRecommendedOption() {
        let raw: [SchemeQuestion] = [
            SchemeQuestion(
                id: "empty_prompt",
                question: "   ",
                options: [SchemeQuestionOption(id: "a", label: "Yes")],
                recommendedOptionId: "a"
            ),
            SchemeQuestion(
                id: "empty_options",
                question: "Valid question?",
                options: [],
                recommendedOptionId: "a"
            ),
            SchemeQuestion(
                id: "valid",
                question: "Accept equivalent fractions?",
                options: [
                    SchemeQuestionOption(id: "a", label: "Yes"),
                    SchemeQuestionOption(id: "b", label: "No, simplified only"),
                ],
                recommendedOptionId: "nonexistent"
            ),
        ]

        let session = SchemeClarificationSession.sanitized(from: raw)
        XCTAssertEqual(session?.questions.count, 1)
        XCTAssertEqual(session?.questions[0].id, "valid")
        XCTAssertEqual(session?.questions[0].recommendedOptionId, "a")
    }

    func testFormattedPromptSectionIncludesOptionAndCustomOtherAnswers() {
        let q1 = SchemeQuestion(
            id: "c1",
            questionRef: "2(b)",
            question: "Should missing units lose 1 mark?",
            options: [
                SchemeQuestionOption(id: "a", label: "Deduct 1 mark", detail: "Require N"),
                SchemeQuestionOption(id: "b", label: "No penalty"),
            ],
            recommendedOptionId: "a"
        )
        let q2 = SchemeQuestion(
            id: "c2",
            questionRef: nil,
            question: "Spelling strictness for chemical names?",
            options: [
                SchemeQuestionOption(id: "a", label: "Accept phonetic spelling"),
                SchemeQuestionOption(id: "b", label: "Exact spelling required"),
            ],
            recommendedOptionId: "a"
        )

        var session = SchemeClarificationSession(
            questions: [q1, q2],
            answers: [
                SchemeQuestionAnswer(questionId: "c1", selectedOptionId: "a", customText: nil),
                SchemeQuestionAnswer(questionId: "c2", selectedOptionId: nil, customText: "Deduct 0.5 mark once per paper"),
            ],
            submittedAt: nil
        )

        // Pending sessions must not leak into marking instructions.
        XCTAssertEqual(session.formattedPromptSection(), "")
        XCTAssertEqual(MarkingQueueActor.markingInstructions(for: nil, clarification: session), "")

        // Once submitted, both option and custom "Other" decisions appear in prompt instructions.
        session.submittedAt = Date()
        XCTAssertFalse(session.isPending)
        XCTAssertTrue(session.isSubmitted)

        let instructions = MarkingQueueActor.markingInstructions(for: nil, clarification: session)
        XCTAssertTrue(instructions.contains("TEACHER CLARIFICATIONS ON THE MARKING SCHEME"))
        XCTAssertTrue(instructions.contains("[Question 2(b)]"))
        XCTAssertTrue(instructions.contains("Deduct 1 mark — Require N"))
        XCTAssertTrue(instructions.contains("[Whole paper]"))
        XCTAssertTrue(instructions.contains("Deduct 0.5 mark once per paper"))
    }
}
