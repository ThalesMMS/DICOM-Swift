//
//  J2KMisalignedTileFixtures.swift
//  DicomCoreTests
//
//  Synthetic JPEG 2000 codestreams whose tiles or image start at odd coordinates of some resolution level (#3848),
//  written by OpenJPEG 2.5.4 and OpenJPH from the images of `J2KMisalignedTileTests.source`, and the reduced images
//  `opj_decompress` reads from them. The tools are not run by the tests.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Codestreams with tiles or images at odd coordinates and what `opj_decompress` reads from them (#3848).
enum J2KMisalignedTileFixtures {
    /// 310x310, 8 bits, `opj_compress -I -q 60 -n 4 -t 300,300`.
    static let tiles300x300 = Data(base64Encoded: """
        /0//UQApAAAAAAE2AAABNgAAAAAAAAAAAAABLAAAASwAAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAEAQAB/5PH3d2YEVBUoS0dg5qUllxnmMSEEx9QL69hfyIfrc2s\
        V82YVfyPrQLD+Al6IUzYuluIHyqLvEGlmO7KZnjuMRlSQv3W2AAASqKSsWKNJSywEomhX3WoYcisbVg1JW9H2tmbtozFaZDupqhySKLxN39qM+nm\
        M/KnpRiyi6d4L0qOyIs7ytzm4wlJCKh0IRD94x+inBQlUAYSCKmsHtv+5WWIgX7jN5vf8b1KUndjDp7fgYYlKYk1mg2xnnli1z3qDlvPQXCl72oq\
        x6X+m+796tc9CG26KPsL5m9wb7AmM6OKzna8GIfune+aha4Yjn3hfgKZcMuqrePRUwtbc879hjOrYUt40zLyUXUbFFmWzhh0FGqqks1GXANvEuDT\
        YKSO24Bu+mMHmxB50OtWGU+a4FgNpksPmxBzqCksmhOSNbVGInsbX5SXfoZMMvehf3SSY4XFVchYUqaYkBMH9EKyK5NwS9Oc6ad5p/jh2KHjGQp7\
        8Jum2w+nNXxc9EXP7oPaassHqTtK+16+Y4EnvLowYrFumEPgWq+A5z5CnOh5BXWjGZ3XoLPiD3siw7khKcQRCYNBC9zhXSe+uWo0H/NF1HznUeQS\
        Kg2F4argIlMF+FDSy22HaAdwwT4TvC+zhBdrMhox4BH22qyeFbLAORmOxhatHxUrq6wa8AMlRITF92gLraC5gLSfT44TU5xQDWBSKtMenkbR5/Hm\
        CILMonKnDaWRCUpbb4pcoLG+mDgRUuqOgKrUzm/52iifreorHFq7a4i4p+Qz8TBkMfqYgK/h6ZBgijA/OjT06iDhrDsmP63Rs0ayi0mODp/CIEG8\
        5W4PQoQF8VOmTAu4uN1cGm89thW1eD6YkHgj7RcfdhXtuven2Qe+jkgcvXoC48+RCe0sToBzmbOyEladfwwiilGP07Jz1bgep2bhRZ3raqtq70YV\
        UR+p9tIlu+fU+EQqLMr3JTIFoXORoFBa32WokkkbejnrVOVt8h+gGizrrdoQl7ryvrqVN121IbHQZUyOkMQ9s6djA0vWM/MDcyPzgVrVLegSI1uI\
        dd8HUpVDaoH34MqqUhh9T8O6f/3B6ShmoOoPuPVBWOPrwJyPR1BMHQ0J+mpRHg9d36CaeNYK5/PYw/k7m+IG2BDh80+/jQ/VOnFUwIsPc8qzBzYA\
        Z1Azgnc9CjCTnMRRE6NKwNhzmDSXtxIjxeLCcxE5Fb4Ak5qJ6Ht5MB7cilLhq+3bilEaLNPPYbhBD3fg7w5QUVfnRSeIatNvzlvl7kIXd9bABlwA\
        dRAiGloRFz6Ycj1AjelVoG3kXgw4QigGIhp4a50/0AeHY5AHhcRGBQb+oq2sRgSl0ATDeqiIJ4D/kAAKAAEAAABLAAH/k8feSBz8GE73RxCtgiSX\
        dSdqckrBUIPX96iOM4SKiSz6M4os+ZRNucA+AsAX3APkv9sCBiWFZqgDwQA9CID/kAAKAAIAAABSAAH/k8fkVAlfO2BKj1ogn/a0wUvXD4udU/hH\
        nxja74Er/wROUjysVBzn2/i1OWS69qAJAACBAUnQB4PADHiASH2aC0QBC0OA/5AACgADAAAAIgAB/5PB94EAAJ/APmBwB8YICnN/AK+AgP/Z
        """)!

    /// 110x100, 8 bits, `opj_compress -I -q 65 -n 4 -t 33,47`.
    static let tiles33x47 = Data(base64Encoded: """
        /0//UQApAAAAAABuAAAAZAAAAAAAAAAAAAAAIQAAAC8AAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAASAAB/5PH5EgRUD3mPFPGaa976/VyZLJNe8K0MH5S8Al6+mli\
        gfVOYjYsbQ6gB8IoFT3yGd+gBMAA1GYYlD+A/5AACgABAAAAUQAB/5PH3jIQ28LrCrCTaHUzo0ALGUjHKYBDcYmqc3yJwB4aAHwigBFqBfQ2QxU5\
        K8m/wAkgBMARZhU/ANQSnZLfwAjAEWs0/5AACgACAAAAVgAB/5PD7x0Q4NF4BRt38hfCKmrE7IKP4VyIXgP6qrYJuqdl/MA+AaAHwigRawH3NVEV\
        OSvJv8A8VACYEWajA5GZtL7mswDUEp2S34D/kAAKAAMAAAA+AAH/k8fqEha8Ctj0RPJqT8B8wiAHwhgRQk3zkkGCeBUYZ8ASABPyYX/ACoARQhaP\
        o+v/f/+QAAoABAAAAFIAAf+Tx+RELk3H+SDU9AVE5r8XFrAMweY1XuA6tAgky/6f5SbWC0TV3MACKAfGGCFvMn5bIXfroA6Od+PusH0BcqAEgMFC\
        Kn//kAAKAAUAAABZAAH/k8fkOi23sL2HoGrIvBMBSR3MIIAzzk6gFBF9A45dycM6wB4aAfAIEWoF9DZDLVscTcAJIA6OEWYVP22hbv1h4uXACOAE\
        YBFrNL+mp/+QAAoABgAAAGAAAf+Tw+8cHOaDIAhXGJlMUJEbWklaokq4G4eeA1POiST1ysA+MPAPgEARawH3NVFOLVscTcA+A2AOjhFmowORmbS+\
        5rOARpdtoW79YeLloASAwUIqf/+QAAoABwAAAEUAAf+Tx+oSE/Uaaxv7H6V/wHzCIB8YMBFCTfOSQYJ4HWsBwBJAGGAT8mF/OkR3wAmgBEARQhaP\
        o+uFGv+QAAoACAAAACQAAf+Tx+oOCSVfStGhX4CgPjDAAIDvRhErgP+QAAoACQAAAC4AAf+Tx+oMCLueLkIhwB8YMAd8I6A+MMAAgP2EWwOgBGAO\
        QR//kAAKAAoAAAAyAAH/k8PyBgaRxbq0k8A8GAbQEsA4OA+MMAZxbgCA/YRbA6AEYA5BH/+QAAoACwAAACsAAf+TwfeBAAHDwH0gwAnLL8AQwHxh\
        AAAAfWkfoARADj//2Q==
        """)!

    /// `opj_decompress -r 2` of `tiles33x47`: 28x25.
    static let tiles33x47Reduced2 = Data(base64Encoded: """
        FhYWFxgaHB4gJCgsMDQ5PkRLUVhfZ293f4qSmh0dHR4fISMmJysvMzc7QEZLUlhfZm52foaRmaElJSUmJykrLjA0Nzs/RElOU1pgZ252foaOmaGp\
        LS0tLi8xMzU3Oz9DR0tQVVphaG92fYaNlqCosTQ0NDU2ODo8PkJGSk5SV1xhaG92fYWNlJ2nr7g6Ojo7PD5AQkRITE9TWF5iZ251fIOLk5qjrbW+\
        Pz8/QEFDRUhJTVFVWF1jaG1zeoGIkJigqLO7w0REREVGSEpMTlJWWV1iZ2xxeH+GjZSdpK23v8hHR0dISUtNUFJVWV1hZmtwdXyCiZCYoKixu8PL\
        S0pLTE1PUVNVWV1gZWluc3h/ho2Tm6OrtL7Gz01NTU5PUVNWV1tfY2dscXV7goiPlp6mrrbBydFOTk5PUFJUV1lcYGRobXJ3fIOJkJefp6+3wsrS\
        T09PUFJTVVhaXWFlaW5zeH2EipGYoKiwucPL009PT1BRU1VXWl1hZWluc3h9hIqRmKCosLjDy9NOTk9PUVJUV1ldYGRobXJ3fIOJkJefp6+4wsrS\
        TU1NTk9RU1VXW19jZ2twdXuBiI+WnqattsDI0UpKSktNT1FTVVhcYGRpbnN4f4WMk5ukq7S+xs9HR0dISkxNUFJWWV1hZmtwdXyCiZCYoKixu8PL\
        RERERUZISkxOUlZaXWJnbHF4f4aNlJ2krbe/yD8/P0BBQ0VISk1RVVleY2htdHqBiJCYoKizu8M6Ojo7PD5AQkRITFBUWF1iZ251fIOLk5qjrbW+\
        NDQ0NTY4Ojw+QkZKTlJXXGJob3Z9hY2UnaevuC0tLS4vMTM2ODs/Q0dMUVZbYmhvdn6GjpahqbEmJicnKSosLzE0ODxARUpPVFthaG93f4eQmqKq\
        HRwdHh8hIyUnKy8yNjtARUpRV15lbXZ9hpCYoQ==
        """)!

    /// 64x48, 8 bits, `opj_compress -I -q 56 -n 4 -d 1,0`.
    static let offsetX = Data(base64Encoded: """
        /0//UQApAAAAAABBAAAAMAAAAAEAAAAAAAAAQQAAADAAAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAZQAB/5PH2FYQ263jqLBJtDrLdBAfBculvlyQyo2DlSZEA/IW\
        SCdu5LfTVVMO+u8LNIaQwB8AkB8woDXxJWtB5b5qb2GSo8YPoD4SQIyOqRw4k6Vt2KASANVA6o3/2Q==
        """)!

    /// 63x48, 8 bits, `opj_compress -I -q 60 -n 4 -d 0,1`.
    static let offsetY = Data(base64Encoded: """
        /0//UQApAAAAAAA/AAAAMQAAAAAAAAABAAAAPwAAADEAAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAgwAB/5PH3mgSgtBsb+5y+MMnBnCK8HdltCjbGMP6SYj8mC1O\
        qiwAiZImf5m60Qkdh96hrz7OnRXLY75jwHxhoH1h4Dac9nVxVxKOBoE8vG9XaIPJ1isDFMB8YaB8gkBfp8UjOgoSjrpnsHWnGqGgDpISjrr4pcf+\
        x03/2Q==
        """)!

    /// 61x53, 8 bits, `opj_compress -I -q 60 -n 4 -d 3,5 -t 32,32`.
    static let offsetXYTiled = Data(base64Encoded: """
        /0//UQApAAAAAABAAAAAOgAAAAMAAAAFAAAAIAAAACAAAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAASAAB/5PH6hoILG//QZwY7DeMB9CQwD4BIB8AgBvsBLwE50fz\
        wDhID4BQMX32LBKNnQEmwAjgDhBahl8Sjriv/5AACgABAAAAUgAB/5PD7A4IOYenPelFZbMitAZwSMD5w0A+AQAb9F7Wl48E9W/IwHwCwHyCADac\
        9nViEo6ddWss3e/APgEgDhBfp8bSEo659/+QAAoAAgAAAEEAAf+Tx94eBi6F9PazsW96xijMiYOTwD4BIA+MGCIYI2IMu5jAOEgHwBgxfNYJO2wD\
        oA4MmNjB/5AACgADAAAATwAB/5PD7hEGRmqlFwIcIiRqPXv8/uRnm8D5w8AfGDAiGgUScCDnDL2nwHwCwD4AwDaduJbfQI4AwD4BIAjAX6fG0p88\
        7//Z
        """)!

    /// `opj_decompress -r 2` of `offsetXYTiled`: 15x13.
    static let offsetXYTiledReduced2 = Data(base64Encoded: """
        ICAiJiovN0BIUl5reIeYLi8xNTk+Rk9XYWx5h5anOjo9QERKUVpibHiFkqGzQ0RGSU5TWmRrdoGOm6u8SUpMT1NZYGlxe4eUobDCTU5QU1ddZG11\
        f4uYpbTGTU5QVFheZW92gIyYprbHTE1PUldcY211f4qXpbTFSEhLTlJXX2hweoaToK/BQEFDR0tQWGFpc3+Lmai6Nzg6PUJHT1hganWCkJ+wKywu\
        MjY7Q01UXml2hJOkHh8hJSkuNUBHUVxpd4aX
        """)!

    /// 41x37, 12 bits, `opj_compress -I -q 80 -n 3 -d 1,1 -t 17,19`.
    static let offsetTiled12Bit = Data(base64Encoded: """
        /0//UQApAAAAAAAqAAAAJgAAAAEAAAABAAAAEQAAABMAAAAAAAAAAAABCwEB/1IADAAAAAEAAgQEAAD/XAARQn9ScAVwBXBHd9N303di/2QAJQAB\
        Q3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAfgAB/5PH8DIQ3CF56eyGwVYtgu+UeJFGl6nlWEorFrbTwA+QPA+wMCFu\
        AwcW/Q0SiL4zU7iSBEWjXm/AB8ReAfSbABz3SMvA9Pc2bjQcFWh2zAbr7IqmuTdAEo663nbUQL5SBoSLf6AF4FBhZzc475h9zEfr/5AACgABAAAA\
        fgAB/5PH9hsSCkP9DhYDju/Zzexx85RdjrI0v3QIdH+3YvbAfYHQPsDAEWpPJc7Zl0UIpSMyv2ISiL4zU7iSBEWjXnDAPrGIB8xIO8MDy+qHrQgd\
        bWQc3oGiqt97CB0EM+5kEo663nbUQL5SBoSLf6AF4FBh/5AACgACAAAAYgAB/5PH/A4Zt3GMBsDvrrvX1SR5PsB94VA+wIARXqvtAYuAIzUwEnbY\
        vKgP9izAPpJQD6SIIh2S2xSUR11/HGIJ01fsc6vAEowIu6DQsIp5325150WBSmX/kAAKAAMAAACAAAH/k8f2HwZFF5YD0SOnTBe4OR56n68DDGNT\
        D5dxT2Z38MnTmd/AD5A8A+kUIXF2VvRB2gN+haeRZ19rJIrAB8ReAfSZABz3M0xJiQKhhCAaDfhJ3O2+Lkun+zvqau3/ftXgVGQbwok86EZsmAGD\
        yh2OgXFaAP+QAAoABAAAAIcAAf+Tx/YgKOM9feF10j9RybaECBnPmjWn0PHY27TyqrbBmNqVe5HAfYHwD6RQEWq1OBhEDXfMuJ43xRlKA36Fp5Fn\
        X2skisA+sWgH0mQ7wwPL6oetCB2VofzWHvQacixGz23Eau3/ftXgVGQbwok86EZsmAGDyh2OgXFaAP+QAAoABQAAAGcAAf+Tx/wSGBbpvU/DYemu\
        T1Gety5GXgnFwH2BcA+wHBFjMNUezUFeuW3oA214SUZi6MA+klAPpJAiHZLbFJRHXX8cYgnTW9RgpLlB4HDSfxOf44+ktxDAb2JOFID/2Q==
        """)!

    /// 41x37, 16 bits, `opj_compress -I -q 100 -n 3 -d 1,1 -t 17,19`.
    static let offsetTiled16Bit = Data(base64Encoded: """
        /0//UQApAAAAAAAqAAAAJgAAAAEAAAABAAAAEQAAABMAAAAAAAAAAAABDwEB/1IADAAAAAEAAgQEAAD/XAARQp9SkAWQBZBHl9OX05di/2QAJQAB\
        Q3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAwAAB/5PH/hREENwheenshsFWLYOe2oSkPKJHr5PMThUCPAGnNBy3VUhx\
        0cAPsDoH8CghbgMHFv0NyuuX7NP49BKIvjNTuJIERaNebkYsVqj/hVl9wAfSkgH8G4Ac9035VnoMbXAEAADkhl6jIukPXGMuYx3Dptiy5mUFQ0+G\
        V+gSjrredtRAvlIGhIt/oAXgUGFnNzjyVRvO9/PWpSd5rk5znnWChqUnSMw3yhBMSlEwiEF4Goh//5AACgABAAAAyAAB/5PH/iBGEgpD/Q4WA47t\
        p+1EQG3BfuE4cQ2mdLVcfr5uv7qnpE776I3AfqLQP7CwEWpPJc7Zl0UIpSMyvbrnjIoeG7ziOhKIvjNTuJIERaNebkYsVqj/hVl9aYPAP0IoB/Bu\
        O8MDy+qHrQgdlaH80+EgUoIgRuuOs7HNAAY0O+In801udRKOut521EC+UgaEi3+gBeBQYWc3OPJVG87389alJ3muTnOedYKGpSdIzDfKEExKUTCI\
        QXgaiH//kAAKAAIAAACKAAH/k8P/AgiACUJI0I5Rz+KWRfwCUqzcdBrAfqGwP4DQEV6r7QGLgCM1MN1/SxJ22LyoD/Ys7WyOPErAPyHoB/BAIh2S\
        2xSUR11/HGIJ01/p0HV0xtowoXscpKnR+T3HEowIu6DQsIp5325150ZHa0pKYmuZb6JZSv6Q2md9nX//kAAKAAMAAADMAAH/k8f+FFAGRReWA9IY\
        eeJiopgNLaixm4EdV7GRjcfS0Xl6U6+JBGjbsWljlAvvwA+wPgH5CAAhcXZW9EHaTcgHKIG4FJIDfoWnkWdfaySKtlUBL12/wAfYUwD9ToAc9035\
        VnoMbXAEAADkhl6jIukPXGMuYx3Dptiy5mUFQ0+GV+io2o9hx2rt/37V4FRkG8KJPOhGbJgBg8oiAxfz5ifqlgTEpOYQgOK4+bXMmBkiduSc50S/\
        N5ja1HDhsPp8h9z/kAAKAAQAAADTAAH/k8f+FFAo4z194XXq+I5pvK4ViBYqsl2AycQ8p7FIRH60113jaui/jjtII1pgwH6jEA/USBFqtTgYRA13\
        zLieN8UQQlID5OR4VmW06AN+haeRZ19rJIq2VQEvXb/Ze8A/QigH8H47wwPL6oetCB2VofzT4SBSgiBG646zsc0ABjQ74ifzTW51au3/ftXgVGQb\
        wok86EZsmAGDyiIDF/PmJ+qWBMSk5hCA4rj5tcyYGSJ25JznRL83mNrUcOGw+nyH3JOc50TD/5AACgAFAAAAlAAB/5PH/hQsGBbpvVFLHfoJl1pn\
        etNcSIqcBx5RYcB+ofAPyCgRYzDVHs1BXrlt6O/eRAYDbXhJRmLpQCLpwD+CKAfqRiIdktsUlEddfxxiCdNf6dB1dMbaMKF7HKSp0fk9xw6O3F9B\
        4HDSfxOf44+ktxDAb/qEKi/iFYQqmCkJ3Q7aqP8lcscdsv/Z
        """)!

    /// 53x41, 8 bits, HTJ2K, `ojph_compress -qstep 0.004 -num_decomps 3 -tile_size {33,47} -image_offset {3,1}`.
    static let htOffsetTiled = Data(base64Encoded: """
        /0//UQApQAAAAAA4AAAAKgAAAAMAAAABAAAAIQAAAC8AAAAAAAAAAAABBwEB/1AACAACAAAAIv9SAAwAAgABAAMEBEAA/1wAFyJnk2eqZ6pnwlA1\
        UDVQeEgaSBpXv/9kABcAAU9wZW5KUEggVmVyIDAuMzIuMC7/kAAKAAAAAACrAAH/k8AF0YAbDd9K1d0L1ev8eRgxzz9mZN4dyd2qkdH9AX3PS4RD\
        Aqi6AMAFVABaYNu//fOAc0kitgADy8AysAwsWmv9Acm+sAAA0LkAwBVwBbj/f+fBfr9fr9t5AIEEEkgggQQSSCAIAAD+H0Se/ZJ7LACTWiTQvgCg\
        F0j/f/9/AQCt1lpr7X/55Rfte+177XuYuuuuuupr3Va1WtVqOQH/kAAKAAEAAADLAAH/k8AFohtxcKTDJQwm68luA3/Eg5YAwAWtABVg328YFIrv\
        dzBQKL4DxQIFu/9AiH2ZAAPLwKL1AGVggLYAwBdHAFqgtUSq3KtEqtyrRKrcq0Sq3KtEqtwCTQPJoHk0DyaB8V5JnwCBBBJIIIEgAPw9AkZJ7LAA\
        LyTQvADALooBbgDX6/V6vV6v1+tz/wCnv6e/p7+nv6e/p7+nv6e/p7+Ly3kB/3//ANBqrbV/9wFF+177XuYuuuupr3Va1Wo0Af/Z
        """)!

    /// 9x9, 8 bits, HTJ2K, `ojph_compress -qstep 0.002 -num_decomps 3 -tile_size {4,4} -image_offset {1,1}`: tiles and bands
    /// of a single sample.
    static let htOneSampleTiles = Data(base64Encoded: """
        /0//UQApQAAAAAAKAAAACgAAAAEAAAABAAAABAAAAAQAAAAAAAAAAAABBwEB/1AACAACAAAAI/9SAAwAAgABAAMEBEAA/1wAFyJvk2+qb6pvwlg1\
        WDVYeFAaUBpfv/9kABcAAU9wZW5KUEggVmVyIDAuMzIuMC7/kAAKAAAAAAAlAAH/k8AJgNf9Aod0AMASQBKAoxIzAIMAA3QA/5AACgABAAAAMAAB\
        /5PACaAEoP98Aod0APoAh3QAwBNAE4CB+QACNACDD/4AALQA/5AACgACAAAAJgAB/5PACYCt/gIHdADAEsASgPgAB3QAgwADdAD/kAAKAAMAAAAs\
        AAH/k8AJoASAT/0Ch3QA/hdzAMASwBKAm/QiswCSAEt0AP+QAAoABAAAADYAAf+TwAJg7fgDB3QAwAlgBID+AId0AP4XcwDAE8ASgCEY8wACtACK\
        5CazAP+QAAoABQAAAC4AAf+TwAJgHfwCh3QAwAkA/hdzAMATQBKAOP4AC3QAkgBLdAD/kAAKAAYAAAAlAAH/k8AJgM/9Aod0AMASQBKAoxIzAPUA\
        x3QA/5AACgAHAAAALwAB/5PAAmAH+gMHdADACUD+AId0AMATQBKAgfkAAjQAtf4yMwD/kAAKAAgAAAAoAAH/k8ACYDH9Aod0AAAAwBLAEoD4AAd0\
        APUAx3QA/9k=
        """)!

    /// 64x48, 8 bits, `opj_compress -I -q 50 -n 4 -t 32,32`: every tile and level starts at an even coordinate.
    static let alignedTiles = Data(base64Encoded: """
        /0//UQApAAAAAABAAAAAMAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAANQAB/5PH2CIQ3CF3tWd8k/8iJQ0XakfdjsA4OAJAIhgjFDPV\
        1MAjADagaID/kAAKAAEAAAA4AAH/k8fYHhIPp8QQ0Bfq0EMNBwGkO8D5w0ASACIaBRO+TxQz1dTAcIA2oYHPgP+QAAoAAgAAADcAAf+Tx9gUDBR+\
        Il7liBjW48AigfMFABV4DBm9oYqgOEAA1If0oB8AgGdqqoP/kAAKAAMAAAA+AAH/k8PpEgwglC3lJx0Se8D5gkD5goAVheb5DBm9oYrAcHAcIDac\
        TwDUh/SgHwCAZ2qqg//Z
        """)!

    /// 63x47, 8 bits, `opj_compress -I -q 50 -n 4`.
    static let singleTile = Data(base64Encoded: """
        /0//UQApAAAAAAA/AAAALwAAAAAAAAAAAAAAPwAAAC8AAAAAAAAAAAABBwEB/1IADAAAAAEAAwQEAAD/XAAXQmc4Z1BnUGdoUAVQBVBHV9NX01di\
        /2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAVwAB/5PH1k4Q3CGdJr3jIvyF53iGwfahTltWmdSZQnuVwRow\
        R+MNyR6tL8K9dV7AfALAfCOANpz2dXFB5b5qb2PBwEcBIF+nxYyOqRyA/9k=
        """)!

    /// 37x35, 8 bits, reversible HTJ2K, `ojph_compress -reversible true -num_decomps 4 -tile_size {36,34}`: the last column and
    /// row are tiles one sample wide and high, without samples at the deepest levels.
    static let reversibleNarrowTile = Data(base64Encoded: """
        /0//UQApQAAAAAAlAAAAIwAAAAAAAAAAAAAAJAAAACIAAAAAAAAAAAABBwEB/1AACAACAAAAAv9SAAwAAgABAAQEBEAB/1wAECBIUFBQUFBQUFBQ\
        SEhI/2QAFwABT3BlbkpQSCBWZXIgMC4zMi4wLv+QAAoAAAAAAPwAAf+TwC0AzfOmJqCvPvgAIn/gg3i4AMAVEAVA3REt/jnitABEKRH9KPm0AMAV\
        kAVwv+qrrkM//zg9WZgAkAAApoj4X/6y8foxuADAFdAFrpyZM2fO7+f1+v1+y3kAAAAAAAAAAAAAAHADTgBpwA1fKlStvgDALVgF7EAkSZIkSZL8\
        +/8BI6enp6enp6dCfgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAkJmZmZmZmZmZ+QTeSb95Jv3km/eSb67Wta1rWdLLLLLLLK6LFixYsWLF97Wta1rW\
        dLLLLLLLK6LFixYsWLF97Wta1rWdznOc5zgSBP+QAAoAAQAAADwAAf+TwBWQBOBebhWHmgEP8/ELdwAq+QC/S3UAwBMAAADvexUAwCqAAOQAJOst\
        WWqIAP+QAAoAAgAAADUAAf+TwBacAVCbLwfHbvZvY/0J6AIBpoQgajoAv/4AD6Bs5gDAJfz6ETQA/5AACgADAAAAFwAB/5PAEoDmAId0AAD/2Q==
        """)!

    /// 37x21, 8 bits, `opj_compress -n 3 -d 1,1`, reversible.
    static let reversibleOffset = Data(base64Encoded: """
        /0//UQApAAAAAAAmAAAAFgAAAAEAAAABAAAAJgAAABYAAAAAAAAAAAABBwEB/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/ZAAlAAFDcmVhdGVk\
        IGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABzAAH/k8+0rBJ4QrmtNPhUmghpo4TnWy1zw+EfB4JMjmzzeurOT5cLmohwiPKmOd5p\
        3QvAOiwfOLA7E/e8CxKOZ6+lWiwpO/H+wHwiQPkLAG8M9K0SjrVxFB5GJAGEH+uB1D7PSje1kQoP/9k=
        """)!

    /// `opj_decompress -r 1` of `reversibleOffset`: 18x10.
    static let reversibleOffsetReduced1 = Data(base64Encoded: """
        HBweICQoLDI4QEhQWmRwfIiYMDAyNDg8QEZMVFxkbniEkJysPT0/QUVJTVNZYWlxe4WRnam5RkZISk5SVlxianJ6hI6aprLCS0tNT1NXW2Fnb3d/\
        iZOfq7fHTExOUFRYXGJocHiAipSgrLjISUlLTVFVWV9lbXV9h5GdqbXFQkJERkpOUlheZm52gIqWoq6+Nzc5Oz9DR01TW2NrdX+Ll6OzJSUnKS0x\
        NTtBSVFZY215hZGh
        """)!

    /// 32x20, three components, Cb and Cr halved horizontally, reversible:
    /// `opj_compress -F 32,20,3,8,u@1x1:2x1:2x1 -mct 0 -n 3 -d 2,0 -t 17,13`.
    static let halvedChromaTiles = Data(base64Encoded: """
        /0//UQAvAAAAAAAiAAAAFAAAAAIAAAAAAAAAEQAAAA0AAAAAAAAAAAADBwEBBwIBBwIB/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/ZAAlAAFD\
        cmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABVAAH/k8+0OBDbsUr0vIMngg+jPkkTx9QQEU+bFn+bWD/PtCAUpMBwHqZB\
        qKAdDAI0f8B8IYARZj/AfCGAFBg/gMA6EBFpwDoYFBq//5AACgABAAAAZQAB/5PPtDwSD6kTx2r3HBWGD1S4YB/H1BAQ/JVChGTYf8fUEBOQ22Z8\
        SPmPwPkCQDoYEWsa7wI0f8B8IYARZj/AfCGAFBg/wPkCgDvBzX83wDoQEWnAOhgUGr//kAAKAAIAAABjAAH/k8+0FAi9W7SXx9QGBip/w+cEA0eg\
        +cMADBeX+j0fwHwhQDoQBr8Jp8B8IUB8IQAFPwBxoHyCQADUoJ34WsABj8A6FAEYCWcRg8vAOhQDogACpxQz1R//kAAKAAMAAABvAAH/k8fUCgWp\
        XQcHw+cGBvK/wPhCC6fA+QFB84YABywMF5f6PR/AfCFAOhAGvwmnwHwhQHwhAAU/AHHA+QJA+QSAO+Eo3wDUoJ34WsABj8A6FAEYCWcRg8vAOhQD\
        ogACpxQz1R//2Q==
        """)!

    /// An image whose last tile has no sample in some bands of the deepest of five decomposition levels (#3852).
    struct DeepTile {
        let width, height, tileWidth, tileHeight: Int
        let reversible: Data
        /// SHA-256 of the 8-bit image `opj_decompress` reads from `reversible`.
        let reversibleDigest: String
        let irreversible: Data
        /// The last tile, row by row, as `opj_decompress` reads it from `irreversible`.
        let irreversibleLastTile: Data
    }

    /// 8 bits, `opj_compress -n 6 -t <tile>`, and the same with `-I -q 50`.
    static let deepTiles = [
        DeepTile(
            width: 512, height: 12, tileWidth: 500, tileHeight: 500,
            reversible: Data(base64Encoded: """
            /0//UQApAAAAAAIAAAAADAAAAAAAAAAAAAAB9AAAAfQAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAH/XAATQEBISFBISFBISFBISFBISFD/ZAAl\
            AAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAFnAAH/k8+0PAkts/Rtx6K/DP9doRnUH8D5AoApX7Hgf8ATQfOIABMc\
            CFhtIwKv8XpAAwkIwBXQfOKAHfwMnyfVH1qRZ+jxrM8CsAeaWQAAGEhL4A1m0cD8iv8RSGiTPD6/BgkCMr+jHyI4w+Q5+ta+Zk8rTx26sZyoDkEm\
            AyDgCZg2NTSZp3/pBmRGap4P+kKDbkkkkkkkkkkkkkkkkkkkkkkkfw5BJmXW30fS1jU0mad/5MdERmqeD/pCg25JJJJJJJJJJJJJJJJJJJJI8AdR\
            rPaWt4H8hP8Qn/kJ/kJgkcNwz4BXYL8nOj97+je8gE62MCsUFDzxZHBGE7nqUXy1J5GqqOcUFCMokr/2s8fJwc8RsiqD81uKvdUzAAAMJCNUKGOK\
            n7Iqg/Nbir3VMwAADCQjVChjip+yKoPzW4q91TMAAAwkI1QoY4qfq8eE/3YqMudoAAAGEhCSBGOKf/+QAAoAAQAAAEIAAf+Tx9oFB9QEAW8BX8A6\
            FB84IAgfBB/AEUD5AwAVfw45T+jbiMASQPkEABQAXH83oVJM3PoP4v/Z
            """)!,
            reversibleDigest: "a45dac6195b6fc545c9fd8a32abdb82262fc6f38b5c4bba3946e32c54f6d88c8",
            irreversible: Data(base64Encoded: """
            /0//UQApAAAAAAIAAAAADAAAAAAAAAAAAAAB9AAAAfQAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAD/XAAjQncgdvB28HbAbwBvAG7gZ1BnUGdo\
            UAVQBVBHV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAfgAB/5PH5CgJNhZsa4AUiPhP7T6RGC9O\
            g9WyHMA+MGApMBSgfAIAAq4/4aA4QAKvJVCwPiPhwA5BJlcrm0odDkEmNst0j7gP4Sfwk/4SfwkgsiqD81sBb/OLsiqD81sBb/OLsiqD81sBb/OL\
            q8eE/3Xr8fYj/5AACgABAAAANQAB/5PB+QFAfYBAACMEc8AfGDgPpBAIIz8AH6B8AwAOPQtnSQegODA3oVH/2Q==
            """)!,
            irreversibleLastTile: Data(base64Encoded: """
            hoaHh4iJiYqKi4uLjY6Oj4+QkZGSkpKSmJiYmZmam5ucnJycnJydnZ6fn6CgoKCgn5+goKGhoqKjo6OjoKChoaKjo6SkpKWloKChoaKio6SkpKSk\
            np6en5+goaGioqKimpqbm5ycnZ6enp6ek5OUlJWVlpeXl5eXjo6Oj5CQkZGSkpKSg4SEhYWGh4eIiIiI
            """)!),
        DeepTile(
            width: 12, height: 512, tileWidth: 250, tileHeight: 250,
            reversible: Data(base64Encoded: """
            /0//UQApAAAAAAAMAAACAAAAAAAAAAAAAAAA+gAAAPoAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAH/XAATQEBISFBISFBISFBISFBISFD/ZAAl\
            AAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAC/AAH/k8+0IBEl+w0BwPYswBGAFDaPw+oJgHRQFCW3YRCPuU0PGThl\
            OcPA+QHAFQARd2UdNJRAkg1BN8HzkoAtEBz9Bsov286RX658AABhIRiU3xF6+bJKNODMj9MGPIZDabtn4H5C/0hfAG0dSCxbp2cLfxY9C7eVdC1G\
            gAAGEhGsANAfLFunarp8ZfMLt5V0KoHAAAYSEUX60B8OpUrz1oifMrEKnminjSD1XxQvx9hVKegzQ/+QAAoAAQAAAM8AAf+Tz7QgGH8oPrYW8YPA\
            fCIAGpVDv8PqCYB0UBQlt2EQj7lNDxnh0KFLwPkBwBOAEXcbHmbn66AeL+D84P8clQBtAA2COxz9Br1nwOXxX5lMAABhIRRUnzNh3Ytg2HDZsW9S\
            SycAym/wP5A/5C/+QvoA6r2gKLqXsYOBfyxbp2cLfxY9C7eVdC1GgAAGEhGsANAfLFunYqi6JNYXbyroSb4AAAwkISu7QH+di5nbA99wk/37M2MW\
            P+L+kApyvMlX08BL/f+QAAoAAgAAAEIAAf+Tz8AKH2gQBdcEF8D5AMA6EAUAf8HzhYB0IBWSaJpnDj3A+QTAEoAsX89Aul7k5cEUAFk7b//Z
            """)!,
            reversibleDigest: "3e805fefcd9498ee640af61fd065f8e34765e331defd01543dd558d48fe4c00d",
            irreversible: Data(base64Encoded: """
            /0//UQApAAAAAAAMAAACAAAAAAAAAAAAAAAA+gAAAPoAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAD/XAAjQncgdvB28HbAbwBvAG7gZ1BnUGdo\
            UAVQBVBHV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAASwAB/5PH3hQRJXDHmpvgt7MCgMD4w4AU\
            I1S1yEfcwHBgEXdkwfEJABz9BsoyjKtOcuA8N4YALFunZwsMLFunaroG/5AACgABAAAAVQAB/5PH5BYYfyg+jT5kX70c88A8GBqAncD4w4AUI1S1\
            yEfcwHBgEXcZ4PwBfiEgDZkc/Qa9anBmjmHoD4b8MCxbp2cLDCxbp2Knwv+QAAoAAgAAAC0AAf+Tw/ICgPsAgAieAD/AfSCABX/B8QQAFZEQmsBw\
            YCxfwP/Z
            """)!,
            irreversibleLastTile: Data(base64Encoded: """
            T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3\
            T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3T05NTE1PUlZcZWx3
            """)!),
        DeepTile(
            width: 62, height: 62, tileWidth: 50, tileHeight: 50,
            reversible: Data(base64Encoded: """
            /0//UQApAAAAAAA+AAAAPgAAAAAAAAAAAAAAMgAAADIAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAH/XAATQEBISFBISFBISFBISFBISFD/ZAAl\
            AAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABlAAH/k8+0FAeCwblrw+oEg+cIDPvQwwwHwz3AOhwHwigRUEcK0xsx\
            v8ARwDowEWRHA4RpkUJ/wBFAEwBKeRQvy2tb38A6LAOmgIPuaI/f05aLTzBJGa4JTAJSf/+QAAoAAQAAAE0AAf+Tx9oLAfICDmvj3S8K4MHziIB0\
            IBFCWR0MzVCYA+/AfCJAEgARauR/FC+r+sB8IsA6SCxbpAaPknD9YY6kM/Wf/5AACgACAAAASgAB/5PPwB4B8IQIaU3m6v9/CT/AEUD5AoAGPwCA\
            /GaAwBHAfCKAT/9/BPgPVn/AOhwHwkiD7l2IpwT8iXREKb//kAAKAAMAAAA6AAH/k8PtAgMzwfOCgfICAAn3AGfAfCFAfCGACVUE7T/AfCHAfCMA\
            LF/VN6FR2JhJ/9k=
            """)!,
            reversibleDigest: "16a49aa6561038b7d1a8d7cd5f30388987aba0294ce5b7152d808684553b959f",
            irreversible: Data(base64Encoded: """
            /0//UQApAAAAAAA+AAAAPgAAAAAAAAAAAAAAMgAAADIAAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAD/XAAjQncgdvB28HbAbwBvAG7gZ1BnUGdo\
            UAVQBVBHV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAARAAB/5PH5A4Hgy8qg+umwfSFgfMFAAz7\
            5K27DAfDgI3AODgHwCAcTNkE9W9xwBHACQArrfIVO/NIgID/kAAKAAEAAAAzAAH/k8H5AsAfMDAOmPrnLgR6b8D4w4ARQlkdDMr8wHwDABFrCIeF\
            nID/kAAKAAIAAAAuAAH/k8P1BoA+UEAIbZbciKYOcKA4QACA/GGgHwCgBPfRYV+A/5AACgADAAAALwAB/5PAfSBAAcD7AOA4IAn3TwBjwHQ4B8AY\
            CVoKBN1HwBEALF//2Q==
            """)!,
            irreversibleLastTile: Data(base64Encoded: """
            f4KGiY2SlpqdoqaqfYCEiIuQlZiboaSoen2ChYiNkpWZnqGleHt/g4aLkJOWm5+jdnl9gISIjZGUmZ2hc3V6fYCFio6Rlpqdb3J2en2Ch4qNkpaa\
            bG9zd3p/hIeKkJOXaWxwdHd8gYSHjZCUZWhtcHN4fYCEiYyQYmVpbHB1en2AhYmNYWRpbG90eXyAhYiM
            """)!),
        DeepTile(
            width: 69, height: 97, tileWidth: 33, tileHeight: 47,
            reversible: Data(base64Encoded: """
            /0//UQApAAAAAABFAAAAYQAAAAAAAAAAAAAAIQAAAC8AAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAH/XAATQEBISFBISFBISFBISFBISFD/ZAAl\
            AAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABXAAH/k8+0FAZINlgZwHwhQHwhAAhfAZ/AOhQHwiAI6wy4tB+gCQAU\
            L8W/wBHAEwAX2A8DhEkc+AjAE0AVQCc54wvcfw8objgFoU8jf3//kAAKAAEAAABuAAH/k8fUBgtJp8PqA4D4QQAIUY8AwfOFgPhDAAlYL0Z/DKiE\
            wPkCwBIAEWslkPsUL8EfwHwjwBMAEWsxDVPzDwOD9BL1G8A6fAFUEWkpaF4A+2i8vLxg3uoLDyhtdFtCmQ/7X/+QAAoAAgAAADIAAf+Tx9oNAHQw\
            Fr56BBJnFC4PwPkBwBGAEXgfA9DPoAmADxPqYP9f/5AACgADAAAAXwAB/5PH1AYIEw/AfCDB84MACQwUX8A6FB84cAjrDj3oU8sxv6B8gUAyfXx2\
            ncARwBUAF9gPDqVLziI/qyPAE0A6aCc54wvcf8FCKl6qCoHpsgsiQn//kAAKAAQAAAByAAH/k8PnBAB/w+oCg+cECX8L88HzhYPnCglYL0Z/Dj31\
            7S/A+QLA+QKAEWslkPstXOJqm8B8I8ATABFrMQ1T8w8OpUuT7/nAOnwDpgARaSloXfq3aLy8qruvAT+/pqj6xbAelTVw4X//kAAKAAUAAAA0AAH/\
            k8PqB4HzgxN9eZ5IuN8eaMnA+QHAEYAReB8OkGegHRxIoowLCv8p/5AACgAGAAAALgAB/5PPtAwILK/AfCCACcA6CAiAwBFAfCEAC38CmsARgBm9\
            5f+QAAoABwAAADYAAf+TwfIBCcPqAgl/wfOCB7/A+QEAByzAfCHAfCEAB14fAqrAOigJVbm17/+QAAoACAAAAB0AAf+TwHwggADA+QDAfCCABwOA\
            /9k=
            """)!,
            reversibleDigest: "14ecdad118319bd242295c80c5912b84eab03b6c248a4008bbf83d8dfee0cee0",
            irreversible: Data(base64Encoded: """
            /0//UQApAAAAAABFAAAAYQAAAAAAAAAAAAAAIQAAAC8AAAAAAAAAAAABBwEB/1IADAAAAAEABQQEAAD/XAAjQncgdvB28HbAbwBvAG7gZ1BnUGdo\
            UAVQBVBHV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAKgAB/5PH3gwGRuyvziDAOCgDggAJIAJF\
            oAjAAumigICA/5AACgABAAAAOQAB/5PB+oIACkjvn8HzA4A+kEAJA1QCv8D5QsARgAlb5gSoAuhewDogEWoF9ICA/5AACgACAAAAHgAB/5PD5goD\
            9Bt6asB8AYARcO+A/5AACgADAAAAMwAB/5PD+AQIGRo/wD7AKB8YQAbfDAcX3KA+AUAOPRc3QqARgDJ+W4CA/5AACgAEAAAAQAAB/5PB+QEAAZ3B\
            +oFA+YGABcoLny3A+ULAfAIACVvmBKgOOpU7wDokA+AQEWoF9C1bHE+AgP+QAAoABQAAACEAAf+Tw+wHABP0os31nf7AfAGAEXDvgP+QAAoABgAA\
            ACQAAf+Tx/YECCfKS8A+wCAG34CAoD4wQAKdgP+QAAoABwAAAC8AAf+TwfqBAAVowfqBAAXKwPvAwAcoQ8A+YGAHfBGgPjBAAq2A/5AACgAIAAAA\
            GgAB/5PA+wCAAcfAfACACID/2Q==
            """)!,
            irreversibleLastTile: Data(base64Encoded: """
            iIyQiIyQiIyQ
            """)!)
    ]
}
