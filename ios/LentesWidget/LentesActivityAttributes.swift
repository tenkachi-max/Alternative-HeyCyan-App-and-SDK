//
//  LentesActivityAttributes.swift
//  Datos de la "actividad en vivo" (pantalla bloqueada y Dynamic Island).
//  OJO: este archivo existe dos veces, idéntico: en ios/LentesWidget/ (la extensión) y en
//  ios/QCSDKDemo/scan/ (la app). Si cambias uno, cambia el otro igual.
//

import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct LentesActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// idle, listening, thinking, speaking, photo, disconnected
        var phase: String
        /// "Escuchando…", "Pensando…", "Listo"…
        var status: String
        /// La última respuesta (o la pregunta en curso), recortada.
        var detail: String
        /// Batería de los lentes (-1 si no se sabe).
        var battery: Int
    }

    var name: String
}
